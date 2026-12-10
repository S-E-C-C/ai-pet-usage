#!/usr/bin/env python3
"""從 OpenRouter 公開 API 產生完整模型價目表。

    python3 Scripts/update-price-list.py            # 抓取並重寫 generated 價目
    python3 Scripts/update-price-list.py cached.json  # 用已下載的回應檔

輸出:Sources/UsageCore/Resources/model-prices-generated.json
規則:
  - 只收有本地 adapter(或已規劃 adapter)的供應商:
      anthropic → claude-code、openai → codex、google → antigravity、x-ai → grok-code
  - 價格為 OpenRouter 回報的每 token 美元 × 1e6(對 anthropic/openai 即官方牌價)。
  - Claude 模型 id 把 '.' 正規化為 '-' 並加 '*' 前綴比對(本地紀錄常帶日期後綴);
    其他供應商一律精確比對,避免 pro/mini 變體誤配。
  - Anthropic 缺 1h 快取寫入價時,依官方 2× input 規則推導(來源欄註明 derived)。
  - 手動維護的 model-prices.json 永遠優先;此檔只補長尾。
  - 價格欄位全數未變的條目沿用舊檔的 effectiveFrom/source:沒變價的日子重跑
    產生零 diff(daily workflow 因此不開空 PR),有變價時 diff 只剩真實變動,
    effectiveFrom 也才真正代表「這組價格自何時生效」。
"""
import json
import math
import os
import sys
import urllib.request
from datetime import date
from pathlib import Path

VENDOR_TO_PROVIDER = {
    "anthropic": "claude-code",
    "openai": "codex",
    "google": "antigravity",
    "x-ai": "grok-code",
}

OUT = Path(__file__).resolve().parent.parent / "Sources/UsageCore/Resources/model-prices-generated.json"
CURATED = OUT.parent / "model-prices.json"  # 手動維護的 curated 檔;RAW 鏡像亦不得覆蓋(審查 grok-4)


def fetch():
    if len(sys.argv) > 1:
        return json.load(open(sys.argv[1]))["data"]
    req = urllib.request.Request(
        "https://openrouter.ai/api/v1/models",
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)["data"]


def per_million(pricing, key, slug):
    raw = pricing.get(key)
    # 上游文件化語意:無此價/免費(真正的 absent)。數字 0/0.0 也是合法免費編碼
    # (bool 除外 —— Python bool 是 int 子類)。注意 JSON 數字形 -0.0(未加引號的
    # -1e-400 underflow)滿足 raw == 0 卻是負零 —— 必須在這裡就驗符號,否則會在
    # copysign 檢查之前被當免費放行(r6 sol MUST-FIX;字串形已擋、數字形補齊)。
    if raw is None or raw in ("", "0") or (
            isinstance(raw, (int, float)) and not isinstance(raw, bool)
            and raw == 0 and math.copysign(1.0, raw) > 0):
        return None
    # malformed ≠ absent(r4 三審同見):bool 會被 float() 強轉成 $1,000,000/M、
    # "1e999" 會變 inf(json 再序列化成毒死 Swift 的 Infinity)、垃圾字串裸拋
    # ValueError、10**400 拋 OverflowError。任何「在場但不合法」的值一律結構化
    # 致命 —— 寧可整次 refresh 紅,也不靜默丟欄位、丟模型、或讓 derived 值頂替。
    if isinstance(raw, bool):
        sys.exit(f"malformed pricing: {slug} {key}={raw!r}(bool 不是價格)")
    try:
        value = float(raw) * 1_000_000
    except (TypeError, ValueError, OverflowError):
        sys.exit(f"malformed pricing: {slug} {key}={raw!r}(無法解析為有限數值)")
    if not math.isfinite(value):
        sys.exit(f"malformed pricing: {slug} {key}={raw!r}(非有限)")
    # 符號用 copysign 判:"-1e-400" 會 underflow 成 -0.0,而 -0.0 < 0 為 False,
    # 直接比較會讓 malformed 負值靜默變 absent(r5 sol MUST-FIX)。
    if math.copysign(1.0, value) < 0:
        sys.exit(f"malformed pricing: {slug} {key}={raw!r}(負值/負零)")
    # 免費編碼已在最前面 return;走到這裡的 0 只能是正 underflow("1e-400")→ 同屬 malformed。
    if value == 0:
        sys.exit(f"malformed pricing: {slug} {key}={raw!r}(underflow 至 0)")
    return round(value, 6)


# effectiveFrom/source 沿用判斷所比對的價格欄位(全部相等才算「未變價」)。
PRICE_FIELDS = ("inputPerMillion", "outputPerMillion", "cacheReadPerMillion",
                "cacheWrite5mPerMillion", "cacheWrite1hPerMillion")

# ── owner disposition registry(#149-A)───────────────────────────────────────
# 版控宣告式政策:讓 generator 產出「POLICY-FILTERED CANDIDATE」——把 owner 已裁定
# 的定價再提議擋在源頭。綁定權威見 IMPLEMENTATION-CONTRACT D1:held/保留值一律取
# 「當前 approved main」,registry 內的 auditBaseline/rejectedValue 僅審計用、程式永不讀。
DISPOSITIONS = Path(__file__).resolve().parent / "pricing-owner-dispositions.json"
SUPPORTED_SCHEMA_VERSION = 1
OPERATIONS = ("reject-add", "reject-remove", "hold-modify")
HOLD_FIELD_CHOICES = frozenset(PRICE_FIELDS)  # hold-modify 的 fields 必為 PRICE_FIELDS 子集
# D2 完整性閘門(per-provider,兩段式)。owner_kept = active reject-remove ∪ active hold。
#   reappeared_all = main ∩ RAW       —— provider「實際在場」訊號:真正在本次 RAW upstream 重現的 main 列
#                                        (含真正重現的 held;交集 ⇒ 新 id/重複不灌水)。
#   observable     = main − owner_kept —— 預期 upstream 仍列出的「active」列(排除 held + reject-remove)。
#   reappeared_obs = observable ∩ RAW  —— observable 中實際重現者。
# (a) zero-collapse:provider 無任何「實際重現」(reappeared_all 為空)→ fail,不分大小(#3a)。修正(#149-A
#     closure Gate 2A):保留列(held / D2)一律「不」算在場訊號,否則一個以 held 為主的 provider 可在 upstream
#     完全消失、卻被消失的 held 列遮蔽成「在場」而靜默通過(concealment)。唯一例外:該 provider 的 baseline
#     全數由 ACTIVE reject-remove 覆蓋(main ⊆ reject_removes)⇒ owner 已明示授權其整體退役 → 回報為「政策
#     例外」而非驗證過的 provider 健康;單一 reject-remove、hold、或 superseded(已排除於集合)皆不得豁免整體
#     消失。健康 provider 的單列自然消失不誤觸(其餘列仍重現 ⇒ reappeared_all 非空),該列交由 D2 保留 + 回報。
# (b) observable 截斷:n_obs ≥ MIN_PROVIDER_ROWS_FOR_GATE 且 2*reappeared_obs < n_obs → fail(低於半數;strict <)。
# 收窄(C-5):owner_kept 僅排除於 (b) 的比值分子分母(亦不算 (a) 的在場)—— 原 round-3b 設計把 owner_kept 加入
#   比值分子,令「多個 held 列」把 active 列的 unexplained collapse 遮蔽成 no-op(masking bug)。排除後,
#   held 列既不助長也不遮蔽 (b)。min-provider-size 豁免保留:observable 不足門檻的小量 churn 交由保留 + 回報。
# grok 本輪明確建議不改 strict < 常數(真實截斷多為近乎全失;#160 各 provider observable 重現率遠高於 0.5)。
MIN_PROVIDER_ROWS_FOR_GATE = 3


def _alias(a: Path, b: Path) -> bool:
    """a 與 b 是否為同一檔。兩者皆存在 → 比 dev+inode(os.path.samefile)—— 辨 hard link
    與大小寫不敏感卷(macOS APFS)上的大小寫別名,此二者 resolve() 後路徑比對會漏(審查
    grok-4/Sol-4)。否則(至少一方不存在,如待寫入的鏡像目標)退回 resolve() 後路徑比對,辨
    symlink 與 `..`。"""
    try:
        if a.exists() and b.exists():
            return os.path.samefile(a, b)
    except OSError:
        pass
    return a.resolve() == b.resolve()


def _no_dup_pairs(pairs):
    """object_pairs_hook:JSON 物件有重複鍵即拋 ValueError(D3「內部矛盾」;json 預設 last-wins
    會讓重複的 schemaVersion/dispositions/operation 靜默覆蓋 → 必須擋)。"""
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError(f"duplicate JSON key: {k!r}")
        d[k] = v
    return d


def _reject_const(tok):
    """parse_constant:拒絕非標準 JSON 常數 NaN/Infinity/-Infinity(Python json 預設接受;
    D3「結構無效」;審查 Sol-4)。"""
    raise ValueError(f"non-standard JSON constant: {tok}")


def _bad_schema_version(ver):
    """合法僅限整數且恰為 SUPPORTED_SCHEMA_VERSION;bool 需排除(Python True == 1,
    否則 'schemaVersion': true 會被當 v1 放行)。"""
    return isinstance(ver, bool) or not isinstance(ver, int) or ver != SUPPORTED_SCHEMA_VERSION


def load_dispositions():
    """載入並驗證 owner disposition registry(fail-closed,D3)。

    缺失 / 壞 JSON / 重複鍵 / 非物件 / 壞 schemaVersion / 壞條目 / 同 key 衝突 → sys.exit。
    合法空 registry(dispositions: [])→ 三者皆空(與「缺失檔案」不同,後者 fail-closed)。
    回傳 (reject_adds:set, reject_removes:set, holds:dict[key]->tuple(fields))。"""
    if not DISPOSITIONS.exists():
        sys.exit(f"pricing-owner-dispositions: 找不到 {DISPOSITIONS} —— 政策缺失一律 fail-closed"
                 f"(合法空政策請明寫 {{'schemaVersion': {SUPPORTED_SCHEMA_VERSION}, 'dispositions': []}})")
    try:
        data = json.loads(DISPOSITIONS.read_text(), object_pairs_hook=_no_dup_pairs,
                           parse_constant=_reject_const)
    except (OSError, ValueError) as e:
        sys.exit(f"pricing-owner-dispositions: 讀取/解析失敗 — {e}")
    if not isinstance(data, dict):
        sys.exit("pricing-owner-dispositions: 最上層必須是物件")
    if _bad_schema_version(data.get("schemaVersion")):
        sys.exit(f"pricing-owner-dispositions: 不支援的 schemaVersion {data.get('schemaVersion')!r}"
                 f"(僅支援整數 {SUPPORTED_SCHEMA_VERSION})")
    disps = data.get("dispositions")
    if not isinstance(disps, list):
        sys.exit("pricing-owner-dispositions: dispositions 必須是陣列")
    reject_adds, reject_removes, holds = set(), set(), {}
    seen = {}
    for i, d in enumerate(disps):
        if not isinstance(d, dict):
            sys.exit(f"pricing-owner-dispositions[{i}]: 條目必須是物件")
        p, m, op = d.get("providerId"), d.get("modelId"), d.get("operation")
        if not isinstance(p, str) or not p:
            sys.exit(f"pricing-owner-dispositions[{i}]: providerId 必須為非空字串,得到 {p!r}")
        if not isinstance(m, str) or not m:
            sys.exit(f"pricing-owner-dispositions[{i}]: modelId 必須為非空字串,得到 {m!r}")
        if op not in OPERATIONS:
            sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): operation 必須為 {OPERATIONS},得到 {op!r}")
        key = (p, m)
        if key in seen:
            sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): 與 operation={seen[key]!r} 衝突/重複"
                     f"(同 (providerId, modelId) 僅允許一條 disposition)")
        seen[key] = op
        # superseded(optional bool,預設 absent=active):owner 顯式解除某 disposition。superseded=true
        # ⇒ inactive,排除於強制集合(仍做結構驗證與 dup-key 檢查,保留審計)。非 bool ⇒ fail-closed。
        sup = d.get("superseded", False)
        if not isinstance(sup, bool):
            sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): superseded 必須為 bool,得到 {sup!r}")
        fields = None
        if op == "hold-modify":
            fields = d.get("fields")
            if not isinstance(fields, list) or not fields:
                sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): hold-modify 需非空 fields 陣列")
            if not all(isinstance(f, str) for f in fields):
                sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): fields 必須全為字串")
            bad = [f for f in fields if f not in HOLD_FIELD_CHOICES]
            if bad:
                sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): fields 含不支援欄位 {bad}"
                         f"(僅允許 {sorted(HOLD_FIELD_CHOICES)})")
            if len(set(fields)) != len(fields):
                sys.exit(f"pricing-owner-dispositions[{i}] ({p}/{m}): fields 含重複欄位 {fields}"
                         f"(內部矛盾,D3)")
        if sup:
            continue  # superseded:inactive(顯式 owner 解除;不進強制集合)
        if op == "reject-add":
            reject_adds.add(key)
        elif op == "reject-remove":
            reject_removes.add(key)
        else:  # hold-modify
            holds[key] = tuple(fields)
    return reject_adds, reject_removes, holds


def load_price_map(path):
    """價目 JSON → {(providerId, modelId): entry};讀不到/形狀不對就當空。

    except ValueError 而非 JSONDecodeError:統攝 UnicodeDecodeError(壞 UTF-8)
    與 3.11+ int 位數上限的裸 ValueError(r4 三審 NIT 收斂;皆為其子類/同類)。"""
    try:
        prev = json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return {}
    if not isinstance(prev, list):
        return {}
    return {(e.get("providerId"), e.get("modelId")): e
            for e in prev if isinstance(e, dict)}


def load_previous():
    """現有 generated 檔(daily workflow 會先以 evergreen 分支內容 seed 此檔)。"""
    return load_price_map(OUT)


def load_main_snapshot():
    """main 基準快照(選配,env PRICING_MAIN_SNAPSHOT 指路徑)。

    用途:上游把價格「徹回到 main 現值」時,provenance 必須正規化回 main 的
    effectiveFrom/source,讓輸出與 main 位元組一致 → workflow 的 changed=false
    才會成立、stale evergreen PR 才關得掉;否則 seed 自分支的比較基準會把徹回
    當成變價、留下 metadata-only 的殭屍 PR(r3 三審同見)。未設 env(本機、
    無分支情境)→ 空映射,行為退回單一 previous 基準。"""
    path = os.environ.get("PRICING_MAIN_SNAPSHOT")
    return load_price_map(path) if path else {}


def main():
    today = date.today().isoformat()
    previous = load_previous()
    main_map = load_main_snapshot()
    reject_adds, reject_removes, holds = load_dispositions()
    # D1:held/保留值的綁定權威 = 當前 approved main。daily workflow 的 seed step 必定在
    # 「還原 evergreen 分支內容」之前就設好 PRICING_MAIN_SNAPSHOT(= main)→ main_map 即 main,
    # 因此 seed 自分支的 OUT/previous 永不會成為 disposition 的保留權威(Gate 3 要求)。
    # 綁定權威一律是「經 PRICING_MAIN_SNAPSHOT 驗證的 current approved main」,絕不隱性退回
    # previous(evergreen 分支/本機舊檔;可能 stale)—— 否則 held/保留值會綁到舊分支輸出(違反 D1)。
    # 已「設定」PRICING_MAIN_SNAPSHOT 卻載入為空/壞/缺(load_price_map 一律回 {})→ fail-closed。
    # 「設定」用 in os.environ 判定:空字串也算設定(grok 審查)—— 否則 export X="" 這類 CI
    # misconfig 會讓 truthiness 檢查被繞過、靜默走無 baseline 路徑。另外:CI(GITHUB_ACTIONS)
    # 下 snapshot 必備,變數缺失亦 fail-closed(CI 絕不應在無 approved-main 快照下產出)。
    snapshot_env = os.environ.get("PRICING_MAIN_SNAPSHOT")
    snapshot_present = "PRICING_MAIN_SNAPSHOT" in os.environ
    in_ci = os.environ.get("GITHUB_ACTIONS") == "true"
    # snapshot 別名 OUT:快照是 approved-main baseline 的來源,若其路徑別名到 OUT(待產出的
    # generated 檔,workflow 中由 evergreen 分支內容 seed),baseline 會綁到分支舊檔而非 main
    # → stale 綁定(D1 違反)。fail-closed(審查 Sol-1)。curated 同理不得充當 main 快照。
    if snapshot_env and (_alias(Path(snapshot_env), OUT) or _alias(Path(snapshot_env), CURATED)):
        sys.exit(f"pricing-owner-dispositions: PRICING_MAIN_SNAPSHOT={snapshot_env!r} 別名到 generated/"
                 f"curated 輸出檔 → fail-closed:approved-main baseline 不得來自待產出/分支 seed 檔(D1)")
    if (snapshot_present or in_ci) and not main_map:
        sys.exit(f"pricing-owner-dispositions: PRICING_MAIN_SNAPSHOT 已設定(值={snapshot_env!r})"
                 f"或 CI 環境(GITHUB_ACTIONS={in_ci}),但 approved-main 快照載入為空/缺/解析失敗 → "
                 f"fail-closed(不得退回 stale previous 當 approved-main baseline;D1)")
    main_baseline = main_map  # 僅取驗證過的 main 快照;previous 只用於 provenance(見下方),不綁 disposition。
    if (reject_adds or reject_removes or holds) and not main_baseline:
        sys.exit("pricing-owner-dispositions: registry 有 disposition 但無 approved-main baseline 可綁定 "
                 "(PRICING_MAIN_SNAPSHOT 未設或載入為空)→ fail-closed,不得以 stale previous 替代(D1)")

    # PRICING_RAW_MIRROR 別名防護:raw 鏡像是「未過濾」的 RAW CANDIDATE,若其路徑解析到 OUT
    # (或 registry/輸入快照),寫鏡像會覆蓋已過濾的 generated 檔 → 被拒定價回流,擊穿 #149-A。
    # fail-fast(寫入前)拒絕任何別名到受保護檔的鏡像路徑(審查 Sol-5)。
    raw_mirror_env = os.environ.get("PRICING_RAW_MIRROR")
    if raw_mirror_env:
        rm = Path(raw_mirror_env)
        protected = [OUT, CURATED, DISPOSITIONS]  # curated 亦受保護(審查 grok-4)
        if snapshot_env:
            protected.append(Path(snapshot_env))
        if any(_alias(rm, q) for q in protected):
            sys.exit(f"PRICING_RAW_MIRROR={raw_mirror_env!r} 別名到受保護檔(generated/curated/registry/"
                     f"snapshot;含 hard link 與大小寫別名)→ fail-closed:未過濾的 RAW 鏡像不得覆蓋已過濾"
                     f"輸出或 curated/政策/輸入(Sol-5/grok-4)")
    # D1 不相容:hold-modify / reject-remove 的目標必須存在於 approved-main baseline,
    # 否則 disposition 與 baseline 矛盾(例:保留一個 main 已無的列)→ fail-closed 並指明。
    for key in sorted(holds) + sorted(reject_removes):
        if key not in main_baseline:
            sys.exit(f"pricing-owner-dispositions: 目標 {key[0]}/{key[1]} 不在 approved-main baseline "
                     f"→ 與 baseline 不相容,fail-closed(D1);請由 owner 更新 registry 或 baseline")
    # D1 conflict:active reject-add 的目標若「存在於」approved-main baseline ⇒ policy/baseline conflict。
    # 不得從「main 出現該列」推斷 owner supersession(Gate 2):fail-closed 並回報,直到 owner 以 superseded
    # 標記或 policy 變更顯式解除。superseded 的 reject-add 已排除於 reject_adds,故不在此觸發(正常流經)。
    for key in sorted(reject_adds):
        if key in main_baseline:
            sys.exit(f"pricing-owner-dispositions: active reject-add {key[0]}/{key[1]} 的目標存在於 "
                     f"approved-main baseline → policy/baseline conflict,fail-closed(不得從 main 出現推斷 "
                     f"supersession;請以 superseded 標記或 owner policy 變更顯式解除)")

    raw_entries = []   # RAW CANDIDATE:純 upstream 鏡像(pre-provenance、pre-disposition)
    entries = []       # POLICY-FILTERED CANDIDATE
    skipped_add, applied_hold = [], []
    for model in fetch():
        slug = model.get("id", "")
        vendor, _, model_slug = slug.partition("/")
        provider = VENDOR_TO_PROVIDER.get(vendor)
        if not provider or not model_slug or ":" in model_slug:
            continue  # 略過未支援供應商與 :free/:extended 之類變體

        pricing = model.get("pricing", {})
        input_pm = per_million(pricing, "prompt", slug)
        output_pm = per_million(pricing, "completion", slug)
        if input_pm is None or output_pm is None:
            continue  # 免費/嵌入類條目對成本計算無意義

        cache_read = per_million(pricing, "input_cache_read", slug)
        write_5m = per_million(pricing, "input_cache_write", slug)
        write_1h = per_million(pricing, "input_cache_write_1h", slug)
        source = f"openrouter.ai/api/v1/models (generated {today})"
        if provider == "claude-code":
            model_id = model_slug.replace(".", "-") + "*"
            if write_5m is not None and write_1h is None:
                write_1h = round(input_pm * 2, 6)  # Anthropic 官方 1h 快取寫入 = 2× input
                source += "; 1h cache write derived as 2x input"
        else:
            model_id = model_slug

        entry = {
            "providerId": provider,
            "modelId": model_id,
            "displayName": model.get("name", model_slug).split(": ", 1)[-1],
            "inputPerMillion": input_pm,
            "outputPerMillion": output_pm,
            "currency": "USD",
            "effectiveFrom": today,
            "source": source,
            "userOverride": False,
        }
        if cache_read is not None:
            entry["cacheReadPerMillion"] = cache_read
        if write_5m is not None:
            entry["cacheWrite5mPerMillion"] = write_5m
        if write_1h is not None:
            entry["cacheWrite1hPerMillion"] = write_1h

        # RAW CANDIDATE 快照:純 upstream 值(未套任何 disposition、未正規化 provenance)。
        # 讓「upstream 實際提議了什麼」與最終 FILTERED 結果永遠可區分(Gate 3 不變式)。
        raw_entries.append(dict(entry))

        key_id = (entry["providerId"], entry["modelId"])
        # reject-add:active reject-add 一律 skip 不發出(目標若在 main 已於前置 D1 conflict exit,不可能到此;
        # superseded 已排除於 reject_adds ⇒ 正常流經)。顯式解除 = superseded 標記或 owner policy 變更,
        # 絕不從「main 出現該列」推斷 supersession(Gate 2)。
        if key_id in reject_adds:
            skipped_add.append(key_id)
            continue
        # hold-modify:範圍內欄位以 approved-main 值覆蓋(main 無該欄 → 刪該欄,即 hold「不存在」)。
        # 範圍外欄位(含 fast 子物件、cacheWrite*)照 upstream 流過,作為一般變更供審查。
        if key_id in holds:
            m_e = main_baseline[key_id]  # 上方 D1 檢查已保證存在
            for f in holds[key_id]:
                if f in m_e:
                    entry[f] = m_e[f]
                else:
                    entry.pop(f, None)
            applied_hold.append(key_id)

        # provenance 沿用優先序(缺鍵雙邊皆為 None 視為相等);在 hold 之後執行,使被 hold 回
        # main 值的列正規化為 main 的 effectiveFrom/source → 零 diff:
        #   1. 價格 == main 快照 → 取 main 的 effectiveFrom/source(徹回歸零 diff);
        #   2. 價格 == previous(evergreen 分支/本機舊檔)→ 保留首見日;
        #   3. 皆不合 → 今天(真變價)。
        main_e = main_map.get(key_id)
        old = previous.get(key_id)
        if main_e and all(main_e.get(f) == entry.get(f) for f in PRICE_FIELDS):
            entry["effectiveFrom"] = main_e.get("effectiveFrom", entry["effectiveFrom"])
            entry["source"] = main_e.get("source", entry["source"])
        elif old and all(old.get(f) == entry.get(f) for f in PRICE_FIELDS):
            entry["effectiveFrom"] = old.get("effectiveFrom", entry["effectiveFrom"])
            entry["source"] = old.get("source", entry["source"])
        entries.append(entry)

    # D2 安全閥:upstream 空 / 無任何支援供應商的定價列 → fail-closed。保留行為(下方)會把
    # 缺少的 main 列補回,若不先擋空 upstream,candidate 會等於 main(零 diff、看似 no-op)而
    # 掩蓋 upstream 失效 —— 既有「schema 非空陣列」防線會被保留行為破壞,故在此補回(D2 安全閥)。
    if not raw_entries:
        sys.exit("pricing-owner-dispositions: upstream 未回傳任何支援供應商的定價列 → "
                 "拒絕以保留行為掩蓋空/異常 upstream 回應(D2 安全閥)")

    # D2 完整性閘門(兩段式;公式見上方 MIN_PROVIDER_ROWS_FOR_GATE 常數註解)。
    owner_kept = set(reject_removes) | set(holds)   # active only(superseded 已排除於集合)
    main_keys_by_provider = {}
    for (p, m) in main_baseline:
        main_keys_by_provider.setdefault(p, set()).add((p, m))
    raw_keys = {(e["providerId"], e["modelId"]) for e in raw_entries}   # set ⇒ 重複 raw 列不灌水
    truncated = []
    exempted_collapse = []        # baseline 全數由 active reject-remove 覆蓋而整體消失 ⇒ owner 政策例外(非健康)
    for p, mk in main_keys_by_provider.items():
        reappeared_all = mk & raw_keys                    # 實際在 RAW upstream 重現的 main 列(含真正重現的 held)
        observable = mk - owner_kept                      # 預期 upstream 仍列出的「active」列(排除 held + reject-remove)
        reappeared_obs = observable & raw_keys             # observable 中實際重現者(交集 ⇒ 新 id/重複不灌水)
        n_obs = len(observable)
        # (a) zero-collapse:provider 無任何「實際重現」→ fail(不分大小,#3a)。held/D2 保留列不算在場(Gate 2A
        #     修正:否則整體消失會被消失的 held 列遮蔽)。唯一例外:baseline 全數由 active reject-remove 覆蓋 ⇒
        #     owner 明示授權整體退役(政策例外,非 provider 健康);單一 reject-remove/hold/superseded 皆不豁免。
        explicit_removal_exception = bool(mk) and mk <= reject_removes
        if not reappeared_all:
            if explicit_removal_exception:
                exempted_collapse.append((p, len(mk)))
            else:
                truncated.append((p, 0, len(mk)))
            continue
        # (b) observable active 列截斷:owner-kept 從分子分母「同時排除」⇒ held 列無法遮蔽 active collapse
        #     (審查收窄 C-5)。保留 min-provider-size 豁免(n_obs ≥ 門檻才套比值),strict < 邊界不變。
        if n_obs >= MIN_PROVIDER_ROWS_FOR_GATE and 2 * len(reappeared_obs) < n_obs:
            truncated.append((p, len(reappeared_obs), n_obs))
    truncated.sort()
    if truncated:
        detail = ", ".join(f"{p}:{r}/{n}" for p, r, n in truncated)
        sys.exit(f"pricing-owner-dispositions: 供應商 {detail}(observable 重現/observable;zero=整個 provider "
                 f"無任何實際重現)歸零或不足其半(實質截斷/部分抓取失敗)→ 拒絕以保留行為掩蓋不完整/異常 upstream "
                 f"回應(D2 完整性閘門;owner-kept 不計入 observable 比值亦不算在場訊號,以免遮蔽 active collapse;真實退役走另行審查)")
    for p, n in sorted(exempted_collapse):
        print(f"-- owner-policy exception: 供應商 {p} 全部 {n} 列(皆 active reject-remove)在 upstream 消失 "
              f"→ owner 明示授權整體退役(政策例外,非驗證過的 provider 健康);D2 逐列保留")

    # D2:把 POLICY-FILTERED CANDIDATE 缺少的每個 approved-main 列逐字補回(保留 + 回報)。
    # 涵蓋 X2(reject-remove)與所有未註冊的 upstream 消失;逐字複製 main 列 → 保有其
    # effectiveFrom/source → 對該列零 diff。owner 核可的退役走另行審查,非此路徑(D2)。
    present = {(e["providerId"], e["modelId"]) for e in entries}
    preserved_reject_remove, preserved_proposed = [], []
    for key, m_e in main_baseline.items():
        if key not in present:
            entries.append(dict(m_e))
            (preserved_reject_remove if key in reject_removes else preserved_proposed).append(key)

    entries.sort(key=lambda e: (e["providerId"], e["modelId"]))
    OUT.write_text(json.dumps(entries, indent=2, ensure_ascii=False) + "\n")

    # 可選 RAW 鏡像(env PRICING_RAW_MIRROR 指路徑):供審計/replay,保 RAW 與 FILTERED 可區分。
    raw_path = os.environ.get("PRICING_RAW_MIRROR")
    if raw_path:
        raw_entries.sort(key=lambda e: (e["providerId"], e["modelId"]))
        Path(raw_path).write_text(json.dumps(raw_entries, indent=2, ensure_ascii=False) + "\n")

    # held-change 證據(Actions log 可見):逐列列出 disposition 作用與保留。
    print(f"-- owner dispositions: {len(reject_adds)} reject-add / {len(reject_removes)} reject-remove "
          f"/ {len(holds)} hold-modify (registry schemaVersion={SUPPORTED_SCHEMA_VERSION})")
    for k in sorted(skipped_add):
        print(f"   reject-add   SKIPPED  {k[0]}/{k[1]}")
    for k in sorted(applied_hold):
        print(f"   hold-modify  APPLIED  {k[0]}/{k[1]} (held to approved-main values)")
    for k in sorted(preserved_reject_remove):
        print(f"   reject-remove KEPT    {k[0]}/{k[1]} (owner-rejected removal)")
    for k in sorted(preserved_proposed):
        print(f"   PRESERVED    {k[0]}/{k[1]} (proposed removal — owner review, not auto-retired)")
    if preserved_proposed:
        print(f"   NOTE: {len(preserved_proposed)} 列因 upstream 不再列出而被保留(D2:不自動退役;"
              f"若要移除請走另行審查的變更)")

    by_provider = {}
    for e in entries:
        by_provider[e["providerId"]] = by_provider.get(e["providerId"], 0) + 1
    print(f"wrote {len(entries)} entries to {OUT}")
    print(by_provider)


if __name__ == "__main__":
    main()
