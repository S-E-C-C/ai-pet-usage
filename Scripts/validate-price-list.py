#!/usr/bin/env python3
"""驗證打包價目表(CI 與本機皆可執行)。

用法: python3 Scripts/validate-price-list.py [--base <git-ref>]

閘門:
  schema(兩份價目檔):非空 JSON 陣列;每筆含 providerId/modelId/
    inputPerMillion/outputPerMillion 且價格為非負數;(providerId, modelId) 不重複。
  漂移(僅 generated 檔,需 --base 指向比較基準):
    條目數變化 ≤ 25;同模型 input/output 價格變動 ≤ 5 倍(任一側為 0 則略過)。
    基準中不存在該檔案時略過漂移閘門(首次引入)。
  漂移例外(Scripts/pricing-drift-allowlist.json):真實變價可超過 5× 時的唯一
    合法通道 —— 逐條 (providerId, modelId, field) 暫時放寬到 maxRatio,必附
    expires(含當日)與 reason。例外「套用」一律讀 --base ref 的版本(git show),
    永不讀工作樹副本:同一 PR 不可能先加例外再使用它,例外必須先由 owner 合併進
    baseline 才生效 —— 與「base ref 驗證器副本」同一反繞過哲學。壞檔/壞條目/
    過期 → 忽略該例外(fail-closed 回到嚴格 5×)並印 note。
    另對「工作樹的 allowlist 檔」做純語法 lint(只驗格式,絕不套用):讓改壞
    例外檔的 PR 當場紅,而不是留到下一個 pricing PR 才靜默退回嚴格模式。

exit 0 = 全過;exit 1 = 任一閘門失敗(stdout 印出原因)。
與每日定價 routine 的代理端閘門相同,此處為 PR 上的機械強制版本;
CI 會以 base ref 的腳本副本執行(防止同一 PR 先弱化驗證器再夾帶壞資料)。
另註:動到價目 JSON 的 PR 也會跑 swift-tests —— Swift Codable 解碼是對
資料更嚴格的端對端驗證,公開 repo 的 macOS runner 免費且僅約 30 秒。
"""
import argparse
import json
import math
import os
import subprocess
import sys
from datetime import date

CURATED = "Sources/UsageCore/Resources/model-prices.json"
GENERATED = "Sources/UsageCore/Resources/model-prices-generated.json"
ALLOWLIST = "Scripts/pricing-drift-allowlist.json"
DISPOSITIONS = "Scripts/pricing-owner-dispositions.json"
REQUIRED = ("providerId", "modelId", "inputPerMillion", "outputPerMillion")
ALLOWLIST_REQUIRED = ("providerId", "modelId", "field", "maxRatio", "expires", "reason")
DRIFT_FIELDS = ("inputPerMillion", "outputPerMillion")
PRICE_FIELDS = ("inputPerMillion", "outputPerMillion", "cacheReadPerMillion",
                "cacheWrite5mPerMillion", "cacheWrite1hPerMillion")
MAX_COUNT_DELTA = 25
MAX_PRICE_RATIO = 5.0

# ── owner disposition registry(#149-A)強制常數 ──────────────────────────────
# 強制一律讀 base ref 的 registry(反繞過),與 drift-allowlist 同哲學:同一 PR 不能
# 先改政策再夾帶被拒的定價變更。本檔自足、不 import repo 模組 —— CI 以 base ref 的
# 驗證器副本執行強制閘門,若 import 工作樹模組會被 PR 掉包而失效(gate 設計 rule 4)。
SUPPORTED_SCHEMA_VERSION = 1
OPERATIONS = ("reject-add", "reject-remove", "hold-modify")
HOLD_FIELD_CHOICES = frozenset(PRICE_FIELDS)

failures = []


def _sane(e):
    """結構健全的價目條目(dict 且 providerId/modelId 為字串)。"""
    return (isinstance(e, dict) and isinstance(e.get("providerId"), str)
            and isinstance(e.get("modelId"), str))


def _held_eq(x, y):
    """held 欄位相等比較。bool 與數值不得相等(Python 0==False / 1==True 陷阱):held 的
    數值 0 不得被改成 False 而視為未變。schema 閘門(is_finite_number)已先拒 bool 價格欄,
    此為跨閘門相依之外的防禦性硬化(審查 grok-3)。"""
    if isinstance(x, bool) != isinstance(y, bool):
        return False
    return x == y


def check(cond, msg):
    if not cond:
        failures.append(msg)


def is_finite_number(v):
    """有限數值(int/float,排除 bool)。巨大整數(如 10**400)在 float() 轉換時
    會拋 OverflowError,一併視為不合法 —— 避免 crash 取代結構化回報(r2 三審同見)。"""
    if not isinstance(v, (int, float)) or isinstance(v, bool):
        return False
    try:
        return math.isfinite(float(v))
    except OverflowError:
        return False


def parse_entries(raw, label):
    try:
        data = json.loads(raw)
    except ValueError as e:  # 統攝 JSONDecodeError/UnicodeDecodeError/digit-limit(r4 NIT 收斂)
        check(False, f"{label}: JSON 解析失敗 — {e}")
        return None
    check(isinstance(data, list) and data, f"{label}: 必須是非空陣列")
    if not isinstance(data, list):
        return None
    seen = set()
    for i, e in enumerate(data):
        if not isinstance(e, dict):
            check(False, f"{label}[{i}]: 條目必須是物件")
            continue
        for key in REQUIRED:
            if key not in e:
                check(False, f"{label}[{i}] ({e.get('modelId', '?')}): 缺少欄位 {key}")
        for key in ("inputPerMillion", "outputPerMillion"):
            # null / bool(Python 的 bool 是 int 子類)/ inf / NaN 都不是合法價格;
            # 缺鍵已由上方回報,這裡只驗證「存在但型別/值不合法」。
            # inf 會被 json 序列化成非標準的 Infinity,Swift 端拒解 → 整份 generated
            # 靜默失效(r2 sol S1;上游若回報 "1e999" 這類值,新模型無 baseline、
            # 漂移閘門管不到,schema 是唯一防線)。
            if key in e:
                v = e[key]
                check(is_finite_number(v) and v >= 0,
                      f"{label}[{i}] ({e.get('modelId', '?')}): {key} 必須為有限非負數,得到 {v!r}")
        # 快取欄位選配,但「在場即需合法」:-1 會靜默少算成本、1e999 → Infinity
        # 一樣毒死 Swift 解碼,而 drift 閘門只看 input/output(r3 luna-ultra MU1)。
        for key in ("cacheReadPerMillion", "cacheWrite5mPerMillion", "cacheWrite1hPerMillion"):
            if key in e:
                v = e[key]
                check(is_finite_number(v) and v >= 0,
                      f"{label}[{i}] ({e.get('modelId', '?')}): {key} 必須為有限非負數,得到 {v!r}")
        # fast(速度模式費率,Claude `speed: "fast"`)選配;在場即需為物件,其數值欄位與標準列同規:
        # input/output 必備且有限非負,快取欄位在場即需合法(-1 少算、1e999 → Infinity 毒死 Swift 解碼,
        # 且 drift 閘門只看頂層 input/output,不看 fast)。
        if "fast" in e:
            f = e["fast"]
            if not isinstance(f, dict):
                check(False, f"{label}[{i}] ({e.get('modelId', '?')}): fast 必須為物件,得到 {f!r}")
            else:
                for key in ("inputPerMillion", "outputPerMillion"):
                    check(key in f and is_finite_number(f[key]) and f[key] >= 0,
                          f"{label}[{i}] ({e.get('modelId', '?')}): fast.{key} 必須為有限非負數,得到 {f.get(key)!r}")
                for key in ("cacheReadPerMillion", "cacheWrite5mPerMillion", "cacheWrite1hPerMillion"):
                    if key in f:
                        check(is_finite_number(f[key]) and f[key] >= 0,
                              f"{label}[{i}] ({e.get('modelId', '?')}): fast.{key} 必須為有限非負數,得到 {f[key]!r}")
        ident = (e.get("providerId"), e.get("modelId"))
        if not all(isinstance(x, str) for x in ident):
            # 非字串 id(如 list)會讓集合運算直接 TypeError crash(r2 sol S4,
            # 先於本 PR 存在);缺鍵雙 None 也會誤報「重複」。一律結構化回報。
            check(False, f"{label}[{i}]: providerId/modelId 必須為字串,得到 {ident!r}")
            continue
        check(ident not in seen, f"{label}: 重複條目 {ident}")
        seen.add(ident)
    return data


def git_show(ref, path):
    result = subprocess.run(["git", "show", f"{ref}:{path}"], capture_output=True)
    return result.stdout if result.returncode == 0 else None


def git_ref_readable(ref):
    """ref 本身是否可解析為 commit(區分「ref 有效但檔缺」vs「ref 不可讀/git 失敗」)。
    git show 失敗時 return None 兩種成因同形,disposition 強制需把後者 fail-closed、
    而非誤當 bootstrap 略過(審查 Finding 4)。"""
    r = subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"],
                       capture_output=True)
    return r.returncode == 0


def git_path_state(ref, path):
    """回傳 ref 下某路徑的三態:'present' / 'absent' / 'error'。

    git_show(None) 混淆「valid ref 但路徑不存在」(= bootstrap,可略過)與各種 git 讀取
    失敗(壞 ref、tree/blob 損壞等,必須 fail-closed)。本函式精確區分(審查 Sol-3/Luna-4):
      ref 不可解析為 commit → error;
      ls-tree 失敗(valid commit 但 tree 讀取錯誤)→ error;
      ls-tree 成功且列出該路徑 → present(注意:tree 列得出不保證 blob 可讀,呼叫端仍須
        檢查 git_show 是否 None 以抓 present-but-unreadable-blob);
      ls-tree 成功但未列出 → absent(valid ref 下路徑確實不存在)。"""
    if not git_ref_readable(ref):
        return "error"
    # --full-tree:path 一律自 repo 根解讀,與 git_show(ref:path)的 root-relative 語意一致。
    # 否則從非 repo-root cwd 執行時,cwd-relative pathspec 會把存在的 blob 誤判為 absent →
    # 誤入 bootstrap-skip、靜默關閉漂移與 disposition 強制(審查 grok-1)。
    r = subprocess.run(["git", "ls-tree", "--full-tree", "--name-only", ref, "--", path], capture_output=True)
    if r.returncode != 0:
        return "error"
    return "present" if r.stdout.strip() else "absent"


def parse_allowlist_entry(e, i, today, on_problem):
    """單條例外的共用解析。合法回傳 ((providerId, modelId, field), maxRatio, expired);
    不合法回傳 None 並經 on_problem 回報。expires 為含當日的 ISO 日期。"""
    if not isinstance(e, dict):
        on_problem(f"allowlist[{i}]: 條目必須是物件")
        return None
    for key in ALLOWLIST_REQUIRED:
        if key not in e:
            on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): 缺少欄位 {key}")
            return None
    for key in ("providerId", "modelId"):
        if not isinstance(e[key], str) or not e[key].strip():
            on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): {key} 必須為非空字串,得到 {e[key]!r}")
            return None
    if e["field"] not in DRIFT_FIELDS:
        on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): field 僅支援 {'/'.join(DRIFT_FIELDS)},得到 {e['field']!r}")
        return None
    ratio = e["maxRatio"]
    # 有限正數:JSON 可寫出 1e999 → inf,inf 會讓 max(5, inf) 形同拆掉上限(r1 NIT#1);
    # 巨大整數經 is_finite_number 結構化拒絕而非 OverflowError crash(r2 三審同見)。
    if not is_finite_number(ratio) or ratio <= 0:
        on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): maxRatio 必須為有限正數,得到 {ratio!r}")
        return None
    if not isinstance(e["reason"], str) or not e["reason"].strip():
        on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): reason 必須為非空字串")
        return None
    try:
        expires = date.fromisoformat(e["expires"])
    except (TypeError, ValueError):
        on_problem(f"allowlist[{i}] ({e.get('modelId', '?')}): expires 必須為 ISO 日期,得到 {e['expires']!r}")
        return None
    return (e["providerId"], e["modelId"], e["field"]), float(ratio), today > expires


def load_allowlist(base_ref):
    """讀取「base ref 的」漂移例外表 → {(providerId, modelId, field): maxRatio}。

    反繞過:永不讀工作樹副本 —— 同一 PR 加的例外在該 PR 上不生效,必須先由
    owner 合併進 baseline。任何解析/欄位/日期問題 → 略過該條並印 note
    (fail-closed:退回嚴格 5×,絕不因壞檔放行資料)。"""
    raw = git_show(base_ref, ALLOWLIST)
    if raw is None:
        return {}
    try:
        data = json.loads(raw)
    except ValueError as e:  # 同 parse_entries:統攝三類解析例外(r4 NIT 收斂)
        print(f"note: {ALLOWLIST}@{base_ref} JSON 解析失敗,忽略全部例外(嚴格模式)— {e}")
        return {}
    if not isinstance(data, list):
        print(f"note: {ALLOWLIST}@{base_ref} 必須是陣列,忽略全部例外(嚴格模式)")
        return {}
    today = date.today()
    out = {}
    for i, e in enumerate(data):
        parsed = parse_allowlist_entry(e, i, today, lambda msg: print(f"note: {msg},略過該例外(嚴格模式)"))
        if parsed is None:
            continue
        key, ratio, expired = parsed
        if expired:
            print(f"note: allowlist[{i}] {key} 已於 {e['expires']} 到期,略過(嚴格模式)")
            continue
        if key in out:
            print(f"note: allowlist[{i}] {key} 重複,採較嚴(較小)的 maxRatio")
            out[key] = min(out[key], ratio)
        else:
            out[key] = ratio
    return out


def lint_allowlist_worktree():
    """對工作樹的 allowlist 檔做純語法 lint(絕不套用為例外)。

    例外「套用」只認 base ref;這裡只保證「動到例外檔的 PR」格式錯誤當場紅,
    而不是合併後才在下一個 pricing PR 靜默退回嚴格模式。檔案不存在 → 略過
    (allowlist 是選配)。過期不是 lint 錯誤(時間性,由套用端處理)。"""
    if os.path.islink(ALLOWLIST):
        # 任何 symlink 一律拒:git 對 symlink 儲存的 blob 是「目標路徑字串」,
        # 合併後 git show 讀到的不是內容 → 套用端解析失敗、整條例外通道靜默
        # 退化成嚴格模式(r3 三審同見;懸空與有效目標皆拒,r2 只擋懸空不夠)。
        check(False, "allowlist: 不得為 symlink(git 儲存連結目標路徑,非檔案內容)")
        return
    if not os.path.exists(ALLOWLIST):
        return
    try:
        with open(ALLOWLIST, "rb") as f:
            data = json.loads(f.read())
    except (OSError, ValueError) as e:  # 同上:統攝三類解析例外
        check(False, f"allowlist: 讀取/解析失敗 — {e}")
        return
    if not isinstance(data, list):
        check(False, "allowlist: 必須是陣列")
        return
    today = date.today()
    for i, e in enumerate(data):
        parse_allowlist_entry(e, i, today, lambda msg: check(False, msg))


def drift_gates(old_entries, new_entries, allowlist):
    # 結構防護:schema 已對壞條目結構化回報(該 run 必紅),這裡只保證 drift 不因
    # unhashable id 拋 TypeError、不因 10**400 除法拋 OverflowError —— crash 的
    # traceback 會蓋掉結構化報告(r3 三審同見)。過濾後條目數在紅 run 中略偏無妨。
    def structurally_sane(e):
        return (isinstance(e, dict) and isinstance(e.get("providerId"), str)
                and isinstance(e.get("modelId"), str))
    old_entries = [e for e in old_entries if structurally_sane(e)]
    new_entries = [e for e in new_entries if structurally_sane(e)]
    delta = len(new_entries) - len(old_entries)
    check(abs(delta) <= MAX_COUNT_DELTA,
          f"generated: 條目數變化 {delta:+d} 超過 ±{MAX_COUNT_DELTA}")
    old_by_id = {(e.get("providerId"), e.get("modelId")): e for e in old_entries}
    for e in new_entries:
        old = old_by_id.get((e.get("providerId"), e.get("modelId")))
        if not old:
            continue
        for key in DRIFT_FIELDS:
            a, b = old.get(key), e.get(key)
            if not is_finite_number(a) or not is_finite_number(b):
                continue  # 非有限/巨整數:schema 已回報;除法會 OverflowError,跳過
            if a == 0 or b == 0:
                continue
            ratio = max(a / b, b / a)
            # 例外只放寬、永不收緊(maxRatio < 5 的例外沒有意義,防呆取 max)。
            allowed = allowlist.get((e.get("providerId"), e.get("modelId"), key))
            limit = max(MAX_PRICE_RATIO, allowed) if allowed is not None else MAX_PRICE_RATIO
            if allowed is not None and MAX_PRICE_RATIO < ratio <= limit:
                print(f"note: 漂移例外套用 {e.get('modelId')} {key} {a} → {b}({ratio:.1f}× ≤ {limit}×)")
            check(ratio <= limit,
                  f"generated {e.get('modelId')}: {key} {a} → {b}({ratio:.1f}×)超過 {limit}× 上限")


def _no_dup_pairs(pairs):
    """object_pairs_hook:JSON 物件有重複鍵即拋 ValueError(D3「內部矛盾」;json 預設 last-wins
    會讓重複的 schemaVersion/dispositions/operation 靜默覆蓋 → 必須擋,generator/validator 對稱)。"""
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError(f"duplicate JSON key: {k!r}")
        d[k] = v
    return d


def _reject_const(tok):
    """parse_constant:拒絕非標準 JSON 常數 NaN/Infinity/-Infinity(D3;審查 Sol-4;與 generator 對稱)。"""
    raise ValueError(f"non-standard JSON constant: {tok}")


def _bad_schema_version(ver):
    """合法僅限整數且恰為 SUPPORTED_SCHEMA_VERSION;bool 需排除(Python True == 1,
    否則 schemaVersion: true 會被當 v1 放行;審查 Finding 4/Sol-4a)。"""
    return isinstance(ver, bool) or not isinstance(ver, int) or ver != SUPPORTED_SCHEMA_VERSION


def _parse_dispositions(raw, label, on_problem):
    """解析 + 結構驗證 owner disposition registry(自足,維持 base-ref 反繞過)。

    回傳 {"reject_adds":set, "reject_removes":set, "holds":dict[key]->tuple} 或 None
    (任何結構問題 → 經 on_problem 回報並回 None;load 端據此 fail-closed/跳過強制)。
    注意:auditBaseline/rejectedValue 等審計欄位刻意不驗、不讀(綁定權威是 main,非 registry)。"""
    try:
        data = json.loads(raw, object_pairs_hook=_no_dup_pairs, parse_constant=_reject_const)
    except ValueError as e:  # 統攝 JSONDecodeError/UnicodeDecodeError/digit-limit/重複鍵/非標準常數
        on_problem(f"dispositions@{label}: JSON 解析失敗 — {e}")
        return None
    if not isinstance(data, dict):
        on_problem(f"dispositions@{label}: 最上層必須是物件")
        return None
    if _bad_schema_version(data.get("schemaVersion")):
        on_problem(f"dispositions@{label}: 不支援的 schemaVersion {data.get('schemaVersion')!r}"
                   f"(僅支援整數 {SUPPORTED_SCHEMA_VERSION})")
        return None
    disps = data.get("dispositions")
    if not isinstance(disps, list):
        on_problem(f"dispositions@{label}: dispositions 必須是陣列")
        return None
    reject_adds, reject_removes, holds = set(), set(), {}
    seen = {}
    ok = True
    for i, d in enumerate(disps):
        if not isinstance(d, dict):
            on_problem(f"dispositions@{label}[{i}]: 條目必須是物件"); ok = False; continue
        p, m, op = d.get("providerId"), d.get("modelId"), d.get("operation")
        if not isinstance(p, str) or not p:
            on_problem(f"dispositions@{label}[{i}]: providerId 必須為非空字串,得到 {p!r}"); ok = False; continue
        if not isinstance(m, str) or not m:
            on_problem(f"dispositions@{label}[{i}]: modelId 必須為非空字串,得到 {m!r}"); ok = False; continue
        if op not in OPERATIONS:
            on_problem(f"dispositions@{label}[{i}] ({p}/{m}): operation 必須為 {OPERATIONS},得到 {op!r}"); ok = False; continue
        key = (p, m)
        if key in seen:
            on_problem(f"dispositions@{label}[{i}] ({p}/{m}): 與 operation={seen[key]!r} 衝突/重複"
                       f"(同 (providerId, modelId) 僅允許一條)"); ok = False; continue
        seen[key] = op
        # superseded(optional bool,預設 absent=active):owner 顯式解除。true ⇒ inactive,排除於強制集合
        # (仍做結構驗證與 dup-key 檢查,保留審計)。非 bool ⇒ fail-closed。
        sup = d.get("superseded", False)
        if not isinstance(sup, bool):
            on_problem(f"dispositions@{label}[{i}] ({p}/{m}): superseded 必須為 bool,得到 {sup!r}"); ok = False; continue
        fields = None
        if op == "hold-modify":
            fields = d.get("fields")
            if not isinstance(fields, list) or not fields:
                on_problem(f"dispositions@{label}[{i}] ({p}/{m}): hold-modify 需非空 fields 陣列"); ok = False; continue
            if not all(isinstance(f, str) for f in fields):
                on_problem(f"dispositions@{label}[{i}] ({p}/{m}): fields 必須全為字串"); ok = False; continue
            bad = [f for f in fields if f not in HOLD_FIELD_CHOICES]
            if bad:
                on_problem(f"dispositions@{label}[{i}] ({p}/{m}): fields 含不支援欄位 {bad}"
                           f"(僅允許 {sorted(HOLD_FIELD_CHOICES)})"); ok = False; continue
            if len(set(fields)) != len(fields):
                on_problem(f"dispositions@{label}[{i}] ({p}/{m}): fields 含重複欄位 {fields}"
                           f"(內部矛盾,D3)"); ok = False; continue
        if sup:
            continue  # superseded:inactive(顯式 owner 解除;不進強制集合)
        if op == "reject-add":
            reject_adds.add(key)
        elif op == "reject-remove":
            reject_removes.add(key)
        else:  # hold-modify
            holds[key] = tuple(fields)
    if not ok:
        return None
    return {"reject_adds": reject_adds, "reject_removes": reject_removes, "holds": holds}


def load_dispositions(base_ref):
    """讀「base ref 的」owner disposition registry → 強制用結構。

    反繞過:永不讀工作樹副本。回傳含 active 旗標的 dict:
      active=False → base 無 registry(首次引入/bootstrap),呼叫端跳過強制(不失敗);
      壞檔/壞結構 → check(False)(fail-closed,D3)且 active=False(絕不以壞政策強制);
      合法(含合法空)→ active=True。"""
    empty = {"active": False, "reject_adds": set(), "reject_removes": set(), "holds": {}}
    # 三態判定(Sol-3/Luna-4):精確區分「路徑缺失」(bootstrap)與各種 git 讀取失敗(fail-closed)。
    state = git_path_state(base_ref, DISPOSITIONS)
    if state == "error":
        check(False, f"dispositions: base ref {base_ref} 無法解析,或其 tree 讀取失敗 → fail-closed"
                     f"(不得把 git 失敗誤當首次引入而略過強制)")
        return empty
    if state == "absent":
        print(f"note: {DISPOSITIONS}@{base_ref} 不存在(ref 可讀),略過 disposition 強制(首次引入/bootstrap)")
        return empty
    raw = git_show(base_ref, DISPOSITIONS)
    if raw is None:
        # tree 列得出此路徑但 blob 讀取失敗(損壞等)→ 非首次引入,fail-closed。
        check(False, f"dispositions: {DISPOSITIONS}@{base_ref} 於 tree 存在但 blob 讀取失敗 → fail-closed")
        return empty
    disp = _parse_dispositions(raw, base_ref, lambda msg: check(False, msg))
    if disp is None:
        return empty  # 壞政策已 fail-closed;不以壞政策強制
    disp["active"] = True
    return disp


def lint_dispositions_worktree():
    """對工作樹的 registry 做純語法 lint(絕不作為強制來源)。

    強制只認 base ref;這裡保證「改壞/刪掉 registry 的 PR」當場紅,而非合併後靜默失效。
    symlink → 拒(git 存連結目標路徑,非內容,合併後 git show 讀不到政策);
    不存在 → 拒(FAIL):此 validator 一旦生效,registry 即為必備檔案(與腳本同批引入);
      工作樹缺檔只可能是「刪除 registry」(steady-state deletion)或 registry 已自 main
      消失(永久停用強制)—— 兩者都須當場紅,不得靜默略過(審查 Finding 1)。bootstrap
      (base 無、worktree 有)不觸此分支;base 無的略過只發生在 base-ref 強制端
      (見 load_dispositions),不會把工作樹缺檔正當化。壞檔/壞結構 → check(False)。"""
    if os.path.islink(DISPOSITIONS):
        check(False, "dispositions: 不得為 symlink(git 儲存連結目標路徑,非檔案內容)")
        return
    if not os.path.exists(DISPOSITIONS):
        check(False, f"dispositions: 工作樹缺少 {DISPOSITIONS} → fail-closed(此 validator 生效後 "
                     f"registry 為必備檔;刪除或移除政策須走另行審查的明確變更,不得靜默略過)")
        return
    try:
        with open(DISPOSITIONS, "rb") as f:
            raw = f.read()
    except OSError as e:
        check(False, f"dispositions: 讀取失敗 — {e}")
        return
    _parse_dispositions(raw, "<worktree>", lambda msg: check(False, msg))


def load_worktree_dispositions():
    """讀「工作樹」registry 的語意政策(僅供 B1 separation 的 policy-change 偵測比較;強制來源仍是
    base ref,反 bypass 不變)。symlink/缺檔/壞檔 ⇒ None —— 這些情形 lint_dispositions_worktree 已
    各自 fail-closed 回報,本函式回 None 僅讓 separation 比較優雅跳過(整體仍為紅)。"""
    if os.path.islink(DISPOSITIONS) or not os.path.exists(DISPOSITIONS):
        return None
    try:
        with open(DISPOSITIONS, "rb") as f:
            raw = f.read()
    except OSError:
        return None
    return _parse_dispositions(raw, "<worktree>", lambda msg: None)  # 錯誤已由 lint 回報


def _policy_sig(disp):
    """語意政策簽章(供 separation 比較):僅 active 強制語意(reject_adds / reject_removes / holds);
    審計欄(id / evidence / approvedBaseline …)與 _comment 不計 —— 故純文件/註解變更不算 policy change。
    superseded 透過「排除於 active 集合」自然反映為簽章差異。disp=None(壞/缺,lint 已 fail)⇒ None。"""
    if disp is None:
        return None
    # hold 的 fields 以 frozenset 正規化:held 欄位語意為「集合」(enforce 以集合迭代),故欄位「順序」
    # 變動不是 policy change —— 否則純重排會誤判 policy_changed=True,夾帶 catalog 變更時 false bundling。
    return (frozenset(disp.get("reject_adds", ())),
            frozenset(disp.get("reject_removes", ())),
            frozenset((k, frozenset(disp["holds"][k])) for k in disp.get("holds", {})))


def enforce_d2_removal(base_entries, candidate_entries, reject_removes):
    """D2 no-unauthorized-removal:候選 generated 必須是 base generated keys 的超集 —— 任何 base 有而
    候選無的列即 FAIL(upstream 消失不得自動退役;owner 核可的移除走另行審查,非 refresh 路徑)。
    **獨立於 registry 是否 active(B2):只要 base generated 存在即強制,bootstrap 窗口亦不例外。**
    reject_removes(來自 base 政策;bootstrap/空 ⇒ 空集)僅用於區分訊息 tag,兩種情形皆 FAIL。
    已知限制:base-ref 讀取無法技術性保證「bootstrap 僅一次」—— 僅為 fail-closed 的移除防護,非一次性擔保。"""
    base_idx = {(e["providerId"], e["modelId"]): e for e in base_entries if _sane(e)}
    cand_idx = {(e["providerId"], e["modelId"]): e for e in candidate_entries if _sane(e)}
    for key in sorted(set(base_idx) - set(cand_idx)):
        tag = ("reject-remove 違規(owner 已拒絕移除)" if key in reject_removes
               else "未授權的移除(upstream 消失不得自動退役;owner 核可移除走另行審查)")
        check(False, f"disposition {tag}:{key[0]}/{key[1]} 在 base 存在但候選已移除(D2)")


def enforce_dispositions(base_entries, candidate_entries, disp):
    """以 disposition 政策強制候選 generated(active 時)。D2 no-unauthorized-removal 已獨立為
    enforce_d2_removal(B2:不耦合 registry active)。本函式:D1-incompat / reject-add conflict /
    reject-add introduced / hold-modify。

    reject-add conflict:active reject-add 目標存在於 base(approved main)→ policy/baseline conflict,
      fail-closed(不得從「main 出現該列」推斷 supersession;Gate 2)。
    reject-add introduced:候選引入「base 沒有」的被拒新增 → FAIL。
    hold-modify:範圍內欄位必須 == base(held 欄位不得變動,含存在性)→ 否則 FAIL。
    D1 不相容:hold/reject-remove 目標不在 base generated → FAIL。"""
    if not disp.get("active"):
        return
    # 註:候選/base generated 的重複 (providerId, modelId) 列由 parse_entries 的「重複條目」檢查
    # 先於此處攔下(fail-closed),故下方 last-wins 索引的輸入恆無重複鍵 —— grok-2 所慮的「重複列
    # 經 last-wins 漏驗」不可達(已確認既有 gate 存在,非新增;見 parse_entries）。
    base_idx = {(e["providerId"], e["modelId"]): e for e in base_entries if _sane(e)}
    cand_idx = {(e["providerId"], e["modelId"]): e for e in candidate_entries if _sane(e)}
    base_keys, cand_keys = set(base_idx), set(cand_idx)
    reject_adds, reject_removes, holds = disp["reject_adds"], disp["reject_removes"], disp["holds"]

    # D1 不相容:hold/reject-remove 目標必須存在於 base generated。
    for key in sorted(holds) + sorted(reject_removes):
        if key not in base_idx:
            check(False, f"disposition {key[0]}/{key[1]}:目標不在 base generated"
                         f"(與 approved baseline 不相容,D1)")

    # D1 conflict:active reject-add 目標若存在於 base(approved main)⇒ policy/baseline conflict。
    # 不得從「base 出現該列」推斷 owner supersession(Gate 2):fail-closed,直到 owner 以 superseded
    # 標記或 policy 變更顯式解除。superseded 的 reject-add 已排除於 reject_adds,不在此觸發(正常流經)。
    for key in sorted(reject_adds):
        if key in base_keys:
            check(False, f"disposition reject-add conflict:{key[0]}/{key[1]} 為 active reject-add,但其目標"
                         f"存在於 base(approved main)→ policy/baseline conflict,fail-closed"
                         f"(不得從 main 出現推斷 supersession;請以 superseded 標記或 owner policy 變更解除)")

    # reject-add introduced:候選引入了 base 沒有的被拒新增。
    for key in sorted(reject_adds):
        if key in cand_keys and key not in base_keys:
            check(False, f"disposition reject-add 違規:候選引入被拒的新增 {key[0]}/{key[1]}")

    # hold-modify:範圍內欄位必須 == base,且「存在性」亦須一致 —— absent 與 explicit null
    # 不得視為相等(X4 要求 cacheRead 維持 absent;僅比 .get() 會讓 null 冒充 absent;Finding 5)。
    for key in sorted(holds):
        if key in base_idx and key in cand_idx:
            b, c = base_idx[key], cand_idx[key]
            for f in holds[key]:
                bp, cp_ = (f in b), (f in c)
                if bp != cp_ or (bp and not _held_eq(b.get(f), c.get(f))):
                    bshow = repr(b.get(f)) if bp else "(absent)"
                    cshow = repr(c.get(f)) if cp_ else "(absent)"
                    check(False, f"disposition hold-modify 違規:{key[0]}/{key[1]} 欄位 {f} "
                                 f"由 {bshow} 變為 {cshow}(held 欄位不得變動,含存在性)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", help="git ref;提供時對 generated 檔執行漂移閘門")
    args = parser.parse_args()

    with open(CURATED, "rb") as f:
        cur_entries = parse_entries(f.read(), "curated")
    with open(GENERATED, "rb") as f:
        new_entries = parse_entries(f.read(), "generated")
    lint_allowlist_worktree()
    lint_dispositions_worktree()

    drift_ran = False
    disp_ran = False
    policy_validated = False
    if args.base and new_entries is not None:
        # 三態(Sol-3/Luna-4):error → fail-closed;absent → 真首次引入;present → 讀 blob。
        gen_state = git_path_state(args.base, GENERATED)
        if gen_state == "error":
            check(False, f"base ref {args.base} 無法解析,或其 tree 讀取失敗 → fail-closed"
                         f"(不得把 git 失敗誤當首次引入而略過漂移/disposition 強制)")
        elif gen_state == "absent":
            # Gate 3 B-A:base 宣告了 owner registry 卻缺少 approved generated catalog ⇒ 不一致 base;不得當
            #   「首次引入」略過強制(否則政策存在卻全無可綁定基準而靜默放行)。真正的首次引入時 registry
            #   亦應缺席(owner 裁定:base catalog 與 registry「兩者皆缺」可保留既有行為)。
            reg_state = git_path_state(args.base, DISPOSITIONS)
            if reg_state == "error":
                check(False, f"base ref {args.base} 的 {DISPOSITIONS} tree 讀取失敗 → fail-closed"
                             f"(不得把 git 失敗誤當首次引入)")
            elif reg_state == "present":
                check(False, f"base 不一致:{args.base} 存在 owner registry({DISPOSITIONS})卻缺少 {GENERATED} "
                             f"(政策宣告無可綁定的 approved catalog)→ fail-closed(非首次引入)")
            else:
                print(f"note: {args.base} 無 {GENERATED}(ref 可讀),略過漂移閘門(首次引入)")
                # 首次 catalog 引入(base 無 generated 亦無 registry):無 base 目錄可比,略過漂移/分離/D2(無 base
                # 列可保護,D2 移除對空 base 恆真;首次引入必然「變更」catalog,bundling 無從分離)。但若此 PR
                # 同時引入 worktree registry,仍對「本次候選 catalog」驗證其相容性(fail-closed;B2「missing
                # base catalog」案):擋住與自身 catalog 矛盾的 disposition。
                disp_wt0 = load_worktree_dispositions()
                if disp_wt0 is not None and new_entries is not None and (
                        disp_wt0["reject_adds"] or disp_wt0["reject_removes"] or disp_wt0["holds"]):
                    enforce_dispositions(new_entries, new_entries, dict(disp_wt0, active=True))
                    policy_validated = True
        else:  # present
            old_raw = git_show(args.base, GENERATED)
            if old_raw is None:
                check(False, f"{GENERATED}@{args.base} 於 tree 存在但 blob 讀取失敗 → fail-closed(非首次引入)")
            else:
                old_entries = parse_entries(old_raw, f"generated@{args.base}")
                if old_entries is not None:
                    drift_gates(old_entries, new_entries, load_allowlist(args.base))
                    drift_ran = True
                    # ── owner disposition 強制:base-ref 政策 + B1 分離 + D1 conflict + B2 獨立 D2 ──
                    disp_base = load_dispositions(args.base)   # 強制權威 = base ref(反 bypass)
                    disp_wt = load_worktree_dispositions()      # 工作樹政策(僅供 separation 偵測)
                    # policy_changed:語意政策簽章差異(active 強制語意;_comment/審計欄不計;superseded 自然反映)
                    policy_changed = _policy_sig(disp_base) != _policy_sig(disp_wt)
                    # Gate 3 B-B2:registry 檔案「存在性」是與 active-policy 簽章相異的分離訊號(owner:presence
                    #   must remain distinct from signature equality)。引入 registry 檔(即使語意為空、簽章等同
                    #   bootstrap ⇒ 不觸發 active 強制)本身即「政策面」變更,不得與 catalog 變更同 PR;簽章僅驅動
                    #   強制,存在性僅驅動分離,兩者相異。
                    registry_introduced = (git_path_state(args.base, DISPOSITIONS) == "absent") and disp_wt is not None
                    policy_surface_changed = policy_changed or registry_introduced
                    # catalog_changed:generated 或 curated 的解析內容相對 base 變動(語意,非 byte)
                    try:
                        base_cur = json.loads(git_show(args.base, CURATED) or b"null")
                    except ValueError:
                        base_cur = None
                    catalog_changed = (old_entries != new_entries) or (base_cur != cur_entries)
                    # B1 分離:policy 面(簽章變更 或 registry 檔首次引入)與 catalog 變更不得同 PR
                    #   (擋「新增/引入 disposition 檔 + 相矛盾 catalog」同 commit)。
                    if policy_surface_changed and catalog_changed:
                        check(False, "B1 分離違規:同一 PR 同時變更 owner policy(registry 內容變更或檔案引入)與 "
                                     "pricing catalog(generated/curated)→ 請拆成獨立的 policy PR 與 catalog PR"
                                     "(policy 變更不得夾帶 catalog 變更,反之亦然)")
                    # base-ref 政策一律強制(catches weaken+smuggle;inactive/bootstrap ⇒ noop)。
                    enforce_dispositions(old_entries, new_entries, disp_base)
                    disp_ran = disp_base.get("active", False)
                    # policy PR(policy 變更且 catalog 不變,含 bootstrap registry 引入):對不變 catalog 驗證新政策相容性。
                    if policy_changed and not catalog_changed and disp_wt is not None:
                        enforce_dispositions(new_entries, new_entries, dict(disp_wt, active=True))
                        policy_validated = True
                    # B2:D2 no-unauthorized-removal 獨立於 registry active(只要 base generated 存在即強制)。
                    enforce_d2_removal(old_entries, new_entries, disp_base.get("reject_removes", set()))

    if failures:
        print(f"FAIL — {len(failures)} 個閘門未通過:")
        for msg in failures:
            print(f"  ✗ {msg}")
        sys.exit(1)
    scope = ("schema" + ("+drift" if drift_ran else "") + ("+dispositions" if disp_ran else "")
             + ("+policy" if policy_validated else ""))
    print(f"PASS — 價目表驗證通過({scope};generated {len(new_entries or [])} 條)")


if __name__ == "__main__":
    main()
