#!/usr/bin/env python3
"""#149-A owner disposition 的確定性測試(generator + validator;真實軌跡 subprocess)。

    python3 Scripts/test-pricing-dispositions.py

generator 測試:把 update-price-list.py 複製到一個 temp 目錄執行,OUT 落在 temp 的
Sources/ 下 —— 絕不碰 repo 的 runtime catalog。validator 測試:建 temp git repo,把
base 狀態 commit 起來,再以工作樹候選 + `--base <base-sha>` 跑真實強制(base-ref 政策)。

每個斷言的預期值在執行前寫死(pre-registration)。exit 0 = 全過;exit 1 = 任一失敗。
本檔為本次 #149-A 實作的 ground-truth 閘門與 falsification 底座(詳見 falsification 區)。
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
# 腳本來源預設指向 repo;falsification 可用 env 覆寫成變異副本(gate 真實性驗證)。
GEN_SRC = Path(os.environ.get("PDISP_GEN_SRC", REPO / "Scripts/update-price-list.py"))
VAL_SRC = Path(os.environ.get("PDISP_VAL_SRC", REPO / "Scripts/validate-price-list.py"))
REGISTRY_SRC = REPO / "Scripts/pricing-owner-dispositions.json"
TESTDATA = Path(__file__).resolve().parent / "testdata/pricing-dispositions"

CURATED_REL = "Sources/UsageCore/Resources/model-prices.json"
GENERATED_REL = "Sources/UsageCore/Resources/model-prices-generated.json"
REGISTRY_REL = "Scripts/pricing-owner-dispositions.json"
ALLOWLIST_REL = "Scripts/pricing-drift-allowlist.json"

# 最小合法 curated(schema 需非空、含必備欄位);validator 每次都讀它。
MIN_CURATED = [{
    "providerId": "claude-code", "modelId": "sonnet*",
    "inputPerMillion": 3.0, "outputPerMillion": 15.0,
    "currency": "USD", "effectiveFrom": "2026-01-01", "source": "test", "userOverride": False,
}]

results = []  # (name, ok, detail)


def record(name, ok, detail=""):
    results.append((name, ok, detail))
    print(f"  {'PASS' if ok else 'FAIL'}  {name}" + (f"  — {detail}" if detail and not ok else ""))


# ── fixture builders ─────────────────────────────────────────────────────────
def orm(mid, name, prompt, completion, **cache):
    pricing = {"prompt": prompt, "completion": completion}
    pricing.update(cache)  # input_cache_read / input_cache_write / input_cache_write_1h
    return {"id": mid, "name": name, "pricing": pricing}


def catalog(*models):
    return {"data": list(models)}


def row(provider, model_id, inp, out, **extra):
    e = {"providerId": provider, "modelId": model_id, "displayName": model_id,
         "inputPerMillion": inp, "outputPerMillion": out, "currency": "USD",
         "effectiveFrom": "2026-01-01", "source": "test-baseline", "userOverride": False}
    e.update(extra)
    return e


def reg(*disps):
    return {"schemaVersion": 1, "dispositions": list(disps)}


def _sup(d, sup):
    if sup:
        d["superseded"] = True
    return d


def d_add(p, m, i="X", sup=False):
    return _sup({"id": i, "providerId": p, "modelId": m, "operation": "reject-add"}, sup)


def d_rm(p, m, i="X", sup=False):
    return _sup({"id": i, "providerId": p, "modelId": m, "operation": "reject-remove"}, sup)


def d_hold(p, m, fields, i="X", sup=False):
    return _sup({"id": i, "providerId": p, "modelId": m, "operation": "hold-modify", "fields": fields}, sup)


def idx(entries):
    return {(e["providerId"], e["modelId"]): e for e in entries}


# ── generator 執行(temp 目錄,OUT 不碰 repo)─────────────────────────────────
def run_generator(cat, main_snapshot, registry, raw_mirror=False, set_snapshot=True, previous_seed=None,
                  raw_mirror_alias_out=False, snapshot_literal=None, ci=False,
                  snapshot_alias_out=False, raw_mirror_hardlink_out=False, raw_mirror_alias_curated=False):
    """回傳 (returncode, output, out_entries|None, raw_entries|None)。
    registry=None → 不寫 registry 檔(測缺失 fail-closed)。
    previous_seed → 先把它寫入 OUT(模擬 evergreen 分支 seed 的既有檔/「previous」),
      用於證明 hold 綁定 main_map 而非 previous(D1/Gate 3 的 stale-branch 防護)。
    raw_mirror_alias_out → 把 PRICING_RAW_MIRROR 指到 OUT 本身(測 Sol-5 別名防護)。
    snapshot_literal → 直接把 PRICING_MAIN_SNAPSHOT 設成此字面值(如 "" 測空字串;覆蓋 set_snapshot)。
    ci → 設 GITHUB_ACTIONS=true(測 CI-required 守衛);否則一律清除以保證決定性。
    snapshot_alias_out → 把 main_snapshot 寫入 OUT 並令 PRICING_MAIN_SNAPSHOT 指向 OUT(測 Sol-1 別名)。
    raw_mirror_hardlink_out → 建 OUT 的 hard link 當 PRICING_RAW_MIRROR(測 grok-4 samefile)。
    raw_mirror_alias_curated → 建 curated 檔並令 PRICING_RAW_MIRROR 指向它(測 grok-4 curated 保護)。"""
    tmp = Path(tempfile.mkdtemp(prefix="pdisp-gen-"))
    try:
        (tmp / "Scripts").mkdir()
        (tmp / "Sources/UsageCore/Resources").mkdir(parents=True)
        shutil.copy(GEN_SRC, tmp / "Scripts/update-price-list.py")
        if registry is not None:
            (tmp / "Scripts/pricing-owner-dispositions.json").write_text(
                registry if isinstance(registry, str) else json.dumps(registry))
        if previous_seed is not None:
            (tmp / "Sources/UsageCore/Resources/model-prices-generated.json").write_text(json.dumps(previous_seed))
        (tmp / "catalog.json").write_text(json.dumps(cat))
        env = dict(os.environ)
        env.pop("GITHUB_ACTIONS", None)  # 決定性:預設非 CI,避免外層 CI 環境洩漏入測試
        if ci:
            env["GITHUB_ACTIONS"] = "true"
        out_path = tmp / "Sources/UsageCore/Resources/model-prices-generated.json"
        curated_path = tmp / "Sources/UsageCore/Resources/model-prices.json"
        if snapshot_literal is not None:
            env["PRICING_MAIN_SNAPSHOT"] = snapshot_literal  # 字面值(含 "")
        elif snapshot_alias_out:
            out_path.write_text(json.dumps(main_snapshot))   # OUT 有內容(= 分支 seed)
            env["PRICING_MAIN_SNAPSHOT"] = str(out_path)      # 快照別名到 OUT(Sol-1)
        elif set_snapshot:
            (tmp / "main.json").write_text(json.dumps(main_snapshot))
            env["PRICING_MAIN_SNAPSHOT"] = str(tmp / "main.json")
        else:
            env.pop("PRICING_MAIN_SNAPSHOT", None)
        if raw_mirror_alias_out:
            env["PRICING_RAW_MIRROR"] = str(out_path)
        elif raw_mirror_hardlink_out:
            if not out_path.exists():
                out_path.write_text(json.dumps(main_snapshot))
            link = tmp / "raw_hardlink.json"
            os.link(out_path, link)                           # OUT 的 hard link(grok-4)
            env["PRICING_RAW_MIRROR"] = str(link)
        elif raw_mirror_alias_curated:
            curated_path.write_text(json.dumps(main_snapshot))
            env["PRICING_RAW_MIRROR"] = str(curated_path)     # 別名到 curated(grok-4)
        elif raw_mirror:
            env["PRICING_RAW_MIRROR"] = str(tmp / "raw.json")
        else:
            env.pop("PRICING_RAW_MIRROR", None)
        p = subprocess.run([sys.executable, str(tmp / "Scripts/update-price-list.py"), str(tmp / "catalog.json")],
                           capture_output=True, text=True, env=env)
        out_file = tmp / "Sources/UsageCore/Resources/model-prices-generated.json"
        out_entries = json.loads(out_file.read_text()) if (p.returncode == 0 and out_file.exists()) else None
        raw_file = tmp / "raw.json"
        raw_entries = json.loads(raw_file.read_text()) if (raw_mirror and raw_file.exists()) else None
        return p.returncode, (p.stdout + p.stderr), out_entries, raw_entries
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ── validator 執行(temp git repo,真實 base-ref 強制)───────────────────────
def _write(tmp, rel, content):
    path = tmp / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content if isinstance(content, str) else json.dumps(content))


def run_validator(base_generated, base_registry, cand_generated, cand_registry,
                  base_allowlist=None, cand_allowlist=None, cand_registry_symlink=None,
                  curated=None, use_base=True, base_ref=None):
    """建 temp git repo:commit base 狀態,再以工作樹候選跑 validator --base <sha>。
    *_registry/*_allowlist=None → 該 ref 無此檔。base_ref 覆寫 → 用它取代實際 base sha
    (測「不可讀 ref」fail-closed)。回傳 (returncode, output)。"""
    curated = curated or MIN_CURATED
    tmp = Path(tempfile.mkdtemp(prefix="pdisp-val-"))
    try:
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        g = lambda *a: subprocess.run(["git", *a], cwd=tmp, capture_output=True, text=True, env=env)
        g("init", "-q")
        shutil.copy(VAL_SRC, tmp / "Scripts/validate-price-list.py") if (tmp / "Scripts").exists() else None
        (tmp / "Scripts").mkdir(exist_ok=True)
        shutil.copy(VAL_SRC, tmp / "Scripts/validate-price-list.py")
        # base 狀態
        _write(tmp, CURATED_REL, curated)
        if base_generated is not None:
            _write(tmp, GENERATED_REL, base_generated)  # None → base 無 generated(測「首次 catalog 引入」absent 分支)
        if base_registry is not None:
            _write(tmp, REGISTRY_REL, base_registry)
        if base_allowlist is not None:
            _write(tmp, ALLOWLIST_REL, base_allowlist)
        g("add", "-A"); g("commit", "-q", "-m", "base")
        base_sha = g("rev-parse", "HEAD").stdout.strip()
        # 工作樹候選(覆寫/刪除)
        _write(tmp, GENERATED_REL, cand_generated)
        reg_path = tmp / REGISTRY_REL
        if reg_path.exists() or reg_path.is_symlink():
            reg_path.unlink()
        if cand_registry_symlink is not None:
            reg_path.symlink_to(cand_registry_symlink)
        elif cand_registry is not None:
            _write(tmp, REGISTRY_REL, cand_registry)
        al_path = tmp / ALLOWLIST_REL
        if al_path.exists():
            al_path.unlink()
        if cand_allowlist is not None:
            _write(tmp, ALLOWLIST_REL, cand_allowlist)
        cmd = [sys.executable, "Scripts/validate-price-list.py"]
        if use_base:
            cmd += ["--base", base_ref if base_ref is not None else base_sha]
        p = subprocess.run(cmd, cwd=tmp, capture_output=True, text=True, env=env)
        return p.returncode, (p.stdout + p.stderr)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ════════════════════════════════════════════════════════════════════════════
# GENERATOR 測試
# ════════════════════════════════════════════════════════════════════════════
def gen_tests():
    print("generator:")
    main = json.loads((TESTDATA / "main-baseline.json").read_text())
    cat = json.loads((TESTDATA / "catalog-reappearance.json").read_text())
    registry = json.loads(REGISTRY_SRC.read_text())

    # G-INT:整合重現(真 registry + 共用 fixtures),逐列對預登記值。
    rc, out, entries, _ = run_generator(cat, main, registry)
    if rc != 0 or entries is None:
        record("G-INT reappearance run", False, f"rc={rc} {out[:200]}")
    else:
        ix = idx(entries)
        checks = []
        checks.append(("neon held out (X1 reject-add)", ("antigravity", "gemini-4-neon") not in ix))
        checks.append(("row count == 11", len(entries) == 11))
        # X2 reject-remove preserved from main(grok-build-0.1 上游消失仍保留;owner-kept 豁免截斷閘門)
        gb = ix.get(("grok-code", "grok-build-0.1"))
        checks.append(("X2 grok-build-0.1 preserved = main", gb is not None and gb["inputPerMillion"] == 1.0 and gb["outputPerMillion"] == 2.0 and gb.get("cacheReadPerMillion") == 0.2))
        # grok-stable-1 正常重現(使 grok-code 非整供應商消失,截斷閘門不誤觸)
        gs = ix.get(("grok-code", "grok-stable-1"))
        checks.append(("grok-stable-1 reappears 1.5/3.0", gs is not None and gs["inputPerMillion"] == 1.5 and gs["outputPerMillion"] == 3.0))
        # unregistered disappearance preserved
        cb = ix.get(("antigravity", "gemini-4-carbon"))
        checks.append(("carbon preserved = main (D2 proposed removal)", cb is not None and cb["inputPerMillion"] == 0.5 and cb["outputPerMillion"] == 1.5))
        # X3 held to main (NOT catalog 0.2/0.9/0.1)
        g3 = ix.get(("antigravity", "gemma-3-27b-it"))
        checks.append(("X3 held to main 0.08/0.35/0.04", g3 is not None and g3["inputPerMillion"] == 0.08 and g3["outputPerMillion"] == 0.35 and g3.get("cacheReadPerMillion") == 0.04))
        # X4 held; catalog's added cacheRead dropped (main has none)
        g4 = ix.get(("antigravity", "gemma-3-4b-it"))
        checks.append(("X4 held 0.05/0.1 + cacheRead dropped", g4 is not None and g4["inputPerMillion"] == 0.05 and g4["outputPerMillion"] == 0.1 and "cacheReadPerMillion" not in g4))
        # X5 held
        g5 = ix.get(("antigravity", "gemma-4-26b-a4b-it"))
        checks.append(("X5 held 0.0675/0.225/0.0375", g5 is not None and g5["inputPerMillion"] == 0.0675 and g5["outputPerMillion"] == 0.225 and g5.get("cacheReadPerMillion") == 0.0375))
        # X6 held in-scope; out-of-scope cacheWrite5m flows through
        g6 = ix.get(("codex", "gpt-oss-120b"))
        checks.append(("X6 in-scope held 0.15/0.6/0.075", g6 is not None and g6["inputPerMillion"] == 0.15 and g6["outputPerMillion"] == 0.6 and g6.get("cacheReadPerMillion") == 0.075))
        checks.append(("X6 out-of-scope cacheWrite5m flows through = 0.1", g6 is not None and g6.get("cacheWrite5mPerMillion") == 0.1))
        # X7 no-op (catalog == main)
        g7 = ix.get(("codex", "gpt-oss-20b"))
        checks.append(("X7 held/no-op 0.03/0.13/0.03", g7 is not None and g7["inputPerMillion"] == 0.03 and g7["outputPerMillion"] == 0.13 and g7.get("cacheReadPerMillion") == 0.03))
        # X7 does NOT overmatch safeguard-20b → changed value flows through
        sg = ix.get(("codex", "gpt-oss-safeguard-20b"))
        checks.append(("safeguard-20b NOT held → changed 0.5/1.0/0.1 flows through", sg is not None and sg["inputPerMillion"] == 0.5 and sg["outputPerMillion"] == 1.0 and sg.get("cacheReadPerMillion") == 0.1))
        # normal rows
        n1 = ix.get(("codex", "gpt-5.6"))
        checks.append(("normal gpt-5.6 passes 1.25/10.0", n1 is not None and n1["inputPerMillion"] == 1.25 and n1["outputPerMillion"] == 10.0))
        n2 = ix.get(("codex", "gpt-6-new"))
        checks.append(("new gpt-6-new added 2.0/8.0", n2 is not None and n2["inputPerMillion"] == 2.0 and n2["outputPerMillion"] == 8.0))
        # held rows normalize provenance to main (zero diff)
        checks.append(("X3 provenance normalized to main", g3 is not None and g3["effectiveFrom"] == "2026-01-01" and g3["source"] == "test-baseline"))
        # out-of-scope change → today's provenance (real change)
        checks.append(("X6 (out-of-scope change) provenance != main", g6 is not None and g6["source"] != "test-baseline"))
        for label, ok in checks:
            record(f"G-INT {label}", ok)

    # ── D1 reject-add 語意矩陣(Gate 2;取代舊 supersede-by-main-presence 設計)──────────────
    # G-ADD-CONFLICT:active reject-add 且目標「存在於」approved main → policy/baseline conflict,fail-closed。
    #   (不得從「main 出現該列」推斷 owner supersession —— 這正是本次合約相對舊設計的反轉。)
    #   main2 = main + neon(含 neon 的完整 provider 覆蓋,truncation 不誤觸);conflict 在處理 catalog 前即 exit。
    main2 = main + [row("antigravity", "gemini-4-neon", 3.0, 15.0)]
    rc, out, entries, _ = run_generator(cat, main2, reg(d_add("antigravity", "gemini-4-neon")))
    record("G-ADD-CONFLICT active reject-add present-in-main → fail-closed conflict (Gate 2)",
           rc != 0 and "conflict" in out)

    # G-ADD-SUPERSEDED-NEW:reject-add 標記 superseded → inactive → 目標即使在 catalog 亦正常流經(顯式解除)。
    #   main 無 neon;catalog 有 neon;superseded 的 reject-add 不阻擋 → neon 發出。
    rc, out, entries, _ = run_generator(cat, main, reg(d_add("antigravity", "gemini-4-neon", sup=True)))
    record("G-ADD-SUPERSEDED-NEW superseded reject-add → target flows through (explicit release)",
           rc == 0 and ("antigravity", "gemini-4-neon") in idx(entries or []))

    # G-ADD-NORMAL:active reject-add 且目標「不在」main(尚未核可)→ skip 不發出(正常拒絕路徑)。
    rc, out, entries, _ = run_generator(cat, main, reg(d_add("antigravity", "gemini-4-neon")))
    record("G-ADD-NORMAL active reject-add absent-from-main → held out (not emitted)",
           rc == 0 and ("antigravity", "gemini-4-neon") not in idx(entries or []))

    # G-RAW:RAW 鏡像與 FILTERED 可區分(raw 含 neon,filtered 不含)
    rc, out, entries, raw = run_generator(cat, main, registry, raw_mirror=True)
    rix, fix = idx(raw or []), idx(entries or [])
    record("G-RAW raw mirror has neon, filtered does not",
           rc == 0 and ("antigravity", "gemini-4-neon") in rix and ("antigravity", "gemini-4-neon") not in fix)

    # G-BIND:hold 綁定 approved-main(main_map),而非 stale previous(evergreen 分支)。
    #   main=0.09(新核可)、previous/OUT=0.08(stale 分支)、catalog=0.2(上游再提議)→ 應 held 到 0.09。
    bind_main = [row("antigravity", "gemma-3-27b-it", 0.09, 0.35, cacheReadPerMillion=0.04)]
    bind_prev = [row("antigravity", "gemma-3-27b-it", 0.08, 0.35, cacheReadPerMillion=0.04)]
    bind_cat = catalog(orm("google/gemma-3-27b-it", "G", "0.0000002", "0.00000035", input_cache_read="0.00000004"))
    rc, out, entries, _ = run_generator(bind_cat, bind_main, reg(d_hold("antigravity", "gemma-3-27b-it",
                                        ["inputPerMillion", "outputPerMillion", "cacheReadPerMillion"])),
                                        previous_seed=bind_prev)
    g = idx(entries or []).get(("antigravity", "gemma-3-27b-it"))
    record("G-BIND hold binds to approved-main (0.09), not stale previous (0.08)",
           rc == 0 and g is not None and g["inputPerMillion"] == 0.09)

    # ── fail-closed 矩陣 ──
    small_main = [row("codex", "gpt-oss-20b", 0.03, 0.13, cacheReadPerMillion=0.03)]
    ok_cat = catalog(orm("openai/gpt-oss-20b", "x", "0.00000003", "0.00000013", input_cache_read="0.00000003"))

    rc, out, _, _ = run_generator(ok_cat, small_main, None)  # 缺 registry
    record("G-FAIL missing registry → fail-closed", rc != 0 and "fail-closed" in out)

    rc, out, _, _ = run_generator(ok_cat, small_main, "{ not json")
    record("G-FAIL malformed JSON → fail-closed", rc != 0)

    rc, out, _, _ = run_generator(ok_cat, small_main, {"schemaVersion": 99, "dispositions": []})
    record("G-FAIL unsupported schemaVersion → fail-closed", rc != 0 and "schemaVersion" in out)

    rc, out, _, _ = run_generator(ok_cat, small_main,
                                  reg(d_hold("codex", "gpt-oss-20b", ["inputPerMillion"]),
                                      d_add("codex", "gpt-oss-20b")))  # 同 key 衝突
    record("G-FAIL conflicting ops same key → fail-closed", rc != 0 and ("衝突" in out or "重複" in out))

    rc, out, _, _ = run_generator(ok_cat, small_main,
                                  reg(d_hold("codex", "nonexistent-model", ["inputPerMillion"])))  # 目標不在 main
    record("G-FAIL D1 incompatible (hold target absent from main) → fail-closed", rc != 0 and "不相容" in out)

    rc, out, _, _ = run_generator(catalog(), small_main, reg())  # 空 upstream
    record("G-FAIL empty upstream → fail-closed (D2 safety valve)", rc != 0 and "安全閥" in out)

    rc, out, _, _ = run_generator(ok_cat, small_main, reg(), set_snapshot=False)  # 有 disp? 空 reg → 無 disp,可過
    record("G-EMPTYREG valid empty registry passes (no disposition)", rc == 0)

    # 空 registry 仍 D2 保留:供應商有另一列重現(provider 未整個消失),其中一列 upstream 消失 → 保留。
    d2_main = [row("codex", "gpt-oss-20b", 0.03, 0.13, cacheReadPerMillion=0.03),
               row("codex", "gpt-5.6", 1.25, 10.0)]
    rc, out, entries, _ = run_generator(catalog(orm("openai/gpt-5.6", "x", "0.00000125", "0.00001")),
                                        d2_main, reg())
    record("G-EMPTYREG-D2 empty registry still preserves disappeared main row (provider still present)",
           rc == 0 and ("codex", "gpt-oss-20b") in idx(entries or []))

    # ── round-1 cross-model review 回歸(各修正對應一條;修正前這些會 pass=漏洞)──
    # Finding 2:PRICING_MAIN_SNAPSHOT 已設定卻載入為空 → fail-closed,不得退回 stale previous。
    rc, out, _, _ = run_generator(ok_cat, [], reg())  # env 已設(預設 set_snapshot)但 main 空
    record("G-FAIL snapshot env set but empty → fail-closed (Finding 2)",
           rc != 0 and "stale previous" in out)

    # Finding 3:某供應商在 approved-main 有 ≥3 列,但本次 RAW upstream 回傳不足其半(含歸零)→ fail。
    collapse_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                     row("antigravity", "a3", 1, 2), row("codex", "gpt-oss-20b", 0.03, 0.13)]
    rc, out, _, _ = run_generator(ok_cat, collapse_main, reg())  # ok_cat 僅 codex → antigravity(3→0)
    record("G-FAIL provider(>=3) collapse to 0 → fail-closed (Finding 3)",
           rc != 0 and "截斷" in out)
    # Finding 3(部分截斷,非歸零):antigravity 4 列,RAW 僅回 1 列(<half)→ fail(Sol-2/Luna-3)。
    trunc_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                  row("antigravity", "a3", 1, 2), row("antigravity", "a4", 1, 2)]
    one_goog = catalog(orm("google/a1", "x", "0.000001", "0.000002"))  # 4→1 = 0.25 < 0.5
    rc, out, _, _ = run_generator(one_goog, trunc_main, reg())
    record("G-FAIL provider partial truncation (<half) → fail-closed (Sol-2/Luna-3)",
           rc != 0 and "截斷" in out)

    three_goog = catalog(orm("google/a1", "x", "0.000001", "0.000002"),
                         orm("google/a2", "x", "0.000001", "0.000002"),
                         orm("google/a3", "x", "0.000001", "0.000002"))
    # 邊界(審查 #3a,政策收緊):小供應商「部分」消失(2→1,未註冊)→ 保留另一列 + PASS
    #   (有效在場=1≠0,n<門檻無比值)。
    partial_main = [row("codex", "gpt-oss-20b", 0.03, 0.13), row("codex", "gpt-5.6", 1.25, 10.0)]
    partial_cat = catalog(orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, entries, _ = run_generator(partial_cat, partial_main, reg())
    record("G-COLLAPSE small provider partial loss (2→1) preserved → PASS",
           rc == 0 and ("codex", "gpt-oss-20b") in idx(entries or []))
    # 小供應商「整個」消失(未註冊)→ FAIL(#3a:zero-collapse 不分供應商大小;舊 floor-3 豁免已移除)。
    rc, out, _, _ = run_generator(three_goog, collapse_main, reg())  # codex(1 列)完全消失,antigravity 滿額
    record("G-ZERO-SMALL small provider total disappearance (undispositioned) → fail-closed (#3a)",
           rc != 0 and "截斷" in out)
    # owner-kept 豁免:某供應商唯一列被 reject-remove 且上游消失 → PASS + 保留(不誤觸 zero-collapse;
    #   否則 owner 的 reject-remove 會被自我否定 —— 見 G-INT grok-code/X2)。
    rc, out, entries, _ = run_generator(three_goog, collapse_main, reg(d_rm("codex", "gpt-oss-20b")))
    record("G-KEPT-EXEMPT sole-row reject-remove vanished → PASS + preserved (owner-kept exempt)",
           rc == 0 and ("codex", "gpt-oss-20b") in idx(entries or []))

    # Finding 3 比值邊界:4 列 main、RAW 回 2 列(恰 half,2*2==4 不 <4)→ PASS(保留另 2 列)。
    four_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                 row("antigravity", "a3", 1, 2), row("antigravity", "a4", 1, 2)]
    two_goog = catalog(orm("google/a1", "x", "0.000001", "0.000002"),
                       orm("google/a2", "x", "0.000001", "0.000002"))
    rc, out, entries, _ = run_generator(two_goog, four_main, reg())
    record("G-RETAIN exactly-half retained (2/4) → PASS (Finding 3 ratio boundary)",
           rc == 0 and len(entries or []) == 4)

    # ── Gate 4:收窄 owner-kept 豁免,held 列不得遮蔽 observable active collapse ───────────────
    # G-MASK-HELD:3 held(h1-h3)+ 3 observable(a1-a3);upstream 完全不含 antigravity。
    #   舊 round-3b 設計(owner_kept 計入比值分子)會算成 effective=3/n=6 → 2*3==6 不 <6 → PASS(masking bug)。
    #   【Gate 2A closure 修正後】antigravity 完全消失 ⇒ reappeared_all 為空 ⇒ 改由 gate (a) zero-collapse 捕捉
    #   (held/保留列不再算在場);斷言(fail-closed + 截斷)不變。gate (b) 的 held-非遮蔽專測見 G-MASK-HELD-RATIO。
    mask_held_main = [row("antigravity", "h1", 1, 2), row("antigravity", "h2", 1, 2), row("antigravity", "h3", 1, 2),
                      row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2), row("antigravity", "a3", 1, 2),
                      row("codex", "gpt-5.6", 1.25, 10.0)]
    mask_held_reg = reg(d_hold("antigravity", "h1", ["inputPerMillion"], i="H1"),
                        d_hold("antigravity", "h2", ["inputPerMillion"], i="H2"),
                        d_hold("antigravity", "h3", ["inputPerMillion"], i="H3"))
    codex_only = catalog(orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, _, _ = run_generator(codex_only, mask_held_main, mask_held_reg)
    record("G-MASK-HELD held rows do NOT mask observable active collapse → fail-closed (Gate 4 C-5)",
           rc != 0 and "截斷" in out)

    # G-DUP-RAW:observable 4 列,upstream 僅重現 a1 但重複 4 次 → set 交集 reappeared=1,2*1<4 → FAIL
    #   (若用 raw 列數=4 會偽裝成 PASS;確認比值分子為集合交集而非 raw 總列)。
    dup_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                row("antigravity", "a3", 1, 2), row("antigravity", "a4", 1, 2),
                row("codex", "gpt-5.6", 1.25, 10.0)]
    dup_cat = catalog(orm("google/a1", "x", "0.000001", "0.000002"),
                      orm("google/a1", "x", "0.000001", "0.000002"),
                      orm("google/a1", "x", "0.000001", "0.000002"),
                      orm("google/a1", "x", "0.000001", "0.000002"),
                      orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, _, _ = run_generator(dup_cat, dup_main, reg())
    record("G-DUP-RAW duplicate raw rows do NOT inflate ratio numerator → fail-closed (Gate 4)",
           rc != 0 and "截斷" in out)

    # G-HELD-NOMASK-OK(對照):1 held + 3 observable 全重現 → PASS(held 不致誤殺健康 observable;held 仍保留)。
    nomask_main = [row("antigravity", "h1", 1, 2),
                   row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2), row("antigravity", "a3", 1, 2),
                   row("codex", "gpt-5.6", 1.25, 10.0)]
    nomask_cat = catalog(orm("google/a1", "x", "0.000001", "0.000002"),
                         orm("google/a2", "x", "0.000001", "0.000002"),
                         orm("google/a3", "x", "0.000001", "0.000002"),
                         orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, entries, _ = run_generator(nomask_cat, nomask_main, reg(d_hold("antigravity", "h1", ["inputPerMillion"])))
    record("G-HELD-NOMASK-OK held row + healthy observable → PASS + held preserved",
           rc == 0 and ("antigravity", "h1") in idx(entries or []))

    # ── Gate 2A closure:保留列(held / D2)不得被當成「在場」訊號;整體消失須 fail-closed ──────────────
    #   在所有 provider-level 消失案例中保留 codex(另一有效 provider)在場,避免全域「空 upstream」安全閥
    #   先行觸發而遮蔽受測行為。codex_present = 僅 codex 在場的 upstream。
    codex_present = catalog(orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    # G-TRUNC-HELD-1ORD:antigravity = 3 held + 1 ordinary,provider 在 upstream 完全消失。observable=1 < 門檻
    #   ⇒ gate (b) 無法捕捉;held 若算在場則 gate (a) 誤放 → 這正是 #149-A closure 的 Gate 2A 缺陷。修正後
    #   reappeared_all 為空 ⇒ gate (a) zero-collapse FAIL。
    g2a_main = [row("antigravity", "h1", 1, 2), row("antigravity", "h2", 1, 2), row("antigravity", "h3", 1, 2),
                row("antigravity", "a1", 1, 2), row("codex", "gpt-5.6", 1.25, 10.0)]
    g2a_reg = reg(d_hold("antigravity", "h1", ["inputPerMillion"], i="H1"),
                  d_hold("antigravity", "h2", ["inputPerMillion"], i="H2"),
                  d_hold("antigravity", "h3", ["inputPerMillion"], i="H3"))
    rc, out, _, _ = run_generator(codex_present, g2a_main, g2a_reg)
    record("G-TRUNC-HELD-1ORD 3 held + 1 ordinary, provider fully gone → fail-closed (Gate 2A)",
           rc != 0 and "截斷" in out)
    # G-TRUNC-HELD-4:antigravity = 4 held(observable=0),provider 完全消失 → gate (a) FAIL(held 不算在場)。
    g2a4_main = [row("antigravity", "h1", 1, 2), row("antigravity", "h2", 1, 2),
                 row("antigravity", "h3", 1, 2), row("antigravity", "h4", 1, 2),
                 row("codex", "gpt-5.6", 1.25, 10.0)]
    g2a4_reg = reg(d_hold("antigravity", "h1", ["inputPerMillion"], i="H1"),
                   d_hold("antigravity", "h2", ["inputPerMillion"], i="H2"),
                   d_hold("antigravity", "h3", ["inputPerMillion"], i="H3"),
                   d_hold("antigravity", "h4", ["inputPerMillion"], i="H4"))
    rc, out, _, _ = run_generator(codex_present, g2a4_main, g2a4_reg)
    record("G-TRUNC-HELD-4 4 held (observable=0), provider fully gone → fail-closed (Gate 2A)",
           rc != 0 and "截斷" in out)
    # G-RM1-ORD1-FAIL:1 reject-remove + 1 ordinary,兩列皆消失。單一 reject-remove 不得豁免「混合」整體消失
    #   (mk ⊄ reject_removes)→ gate (a) FAIL。
    rm1_main = [row("antigravity", "rr1", 1, 2), row("antigravity", "a1", 1, 2),
                row("codex", "gpt-5.6", 1.25, 10.0)]
    rc, out, _, _ = run_generator(codex_present, rm1_main, reg(d_rm("antigravity", "rr1", i="RR1")))
    record("G-RM1-ORD1-FAIL 1 reject-remove + 1 ordinary, both gone → fail-closed (single rr no exempt)",
           rc != 0 and "截斷" in out)
    # G-RM1-HOLD1-FAIL:1 reject-remove + 1 hold,兩列皆消失。mk ⊄ reject_removes(hold 不算)→ gate (a) FAIL。
    rmh_main = [row("antigravity", "rr1", 1, 2), row("antigravity", "h1", 1, 2),
                row("codex", "gpt-5.6", 1.25, 10.0)]
    rmh_reg = reg(d_rm("antigravity", "rr1", i="RR1"), d_hold("antigravity", "h1", ["inputPerMillion"], i="H1"))
    rc, out, _, _ = run_generator(codex_present, rmh_main, rmh_reg)
    record("G-RM1-HOLD1-FAIL 1 reject-remove + 1 hold, both gone → fail-closed (mixed collapse no exempt)",
           rc != 0 and "截斷" in out)
    # G-ALL-RM-EXEMPT:antigravity 的 baseline 全數(3 列)皆 active reject-remove,全部消失 → owner 明示授權整體
    #   退役 ⇒ PASS + 回報 owner-policy exception + D2 逐列保留(回報為政策例外,非驗證過的 provider 健康)。
    allrm_main = [row("antigravity", "rr1", 1, 2), row("antigravity", "rr2", 1, 2),
                  row("antigravity", "rr3", 1, 2), row("codex", "gpt-5.6", 1.25, 10.0)]
    allrm_reg = reg(d_rm("antigravity", "rr1", i="RR1"), d_rm("antigravity", "rr2", i="RR2"),
                    d_rm("antigravity", "rr3", i="RR3"))
    rc, out, entries, _ = run_generator(codex_present, allrm_main, allrm_reg)
    record("G-ALL-RM-EXEMPT whole baseline all reject-remove, all gone → PASS + policy exception + preserved",
           rc == 0 and "owner-policy exception" in out
           and ("antigravity", "rr1") in idx(entries or []) and ("antigravity", "rr3") in idx(entries or []))
    # G-MASK-HELD-RATIO:3 held + 3 observable;upstream 僅重現 1 observable(a1)⇒ provider 在場(gate (a) 不短路),
    #   但 observable 比值 1/3 < half ⇒ gate (b) FAIL。held 不進比值分子分母(C-5),否則會被遮蔽成 PASS。
    #   此為 gate (b) 的 held-非遮蔽專測,與 G-MASK-HELD 的整體消失(gate (a))互補。
    ratio_main = [row("antigravity", "h1", 1, 2), row("antigravity", "h2", 1, 2), row("antigravity", "h3", 1, 2),
                  row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2), row("antigravity", "a3", 1, 2),
                  row("codex", "gpt-5.6", 1.25, 10.0)]
    ratio_reg = reg(d_hold("antigravity", "h1", ["inputPerMillion"], i="H1"),
                    d_hold("antigravity", "h2", ["inputPerMillion"], i="H2"),
                    d_hold("antigravity", "h3", ["inputPerMillion"], i="H3"))
    ratio_cat = catalog(orm("google/a1", "x", "0.000001", "0.000002"),
                        orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, _, _ = run_generator(ratio_cat, ratio_main, ratio_reg)
    record("G-MASK-HELD-RATIO held rows do NOT mask observable ratio collapse (1/3) → fail-closed (C-5)",
           rc != 0 and "截斷" in out)
    # G-HELD-REAPPEAR:held 列在 upstream 真正重現 → 認列為實際在場(進 reappeared_all),其值仍 hold 到 main
    #   (非 catalog 再提議值);同 provider 的未註冊列自然消失交由 D2 保留。
    hr_main = [row("antigravity", "h1", 1, 2), row("antigravity", "a1", 1, 2),
               row("codex", "gpt-5.6", 1.25, 10.0)]
    hr_cat = catalog(orm("google/h1", "x", "0.000009", "0.000002"),   # held 列真正重現(再提議 input=9,應 hold 回 1)
                     orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, entries, _ = run_generator(hr_cat, hr_main, reg(d_hold("antigravity", "h1", ["inputPerMillion"], i="H1")))
    hr_ix = idx(entries or [])
    hr_h1 = hr_ix.get(("antigravity", "h1"))
    record("G-HELD-REAPPEAR held row genuinely reappears → recognized present + value held to main + sibling preserved",
           rc == 0 and hr_h1 is not None and hr_h1["inputPerMillion"] == 1.0 and ("antigravity", "a1") in hr_ix)
    # G-SUP-RM-NOEXEMPT:antigravity 唯一列為 SUPERSEDED reject-remove,在 upstream 消失。superseded 已排除於
    #   active 集合 ⇒ 不具整體消失豁免資格 → gate (a) FAIL(對照 active reject-remove 的 G-KEPT-EXEMPT)。
    sup_main = [row("antigravity", "rr1", 1, 2), row("codex", "gpt-5.6", 1.25, 10.0)]
    rc, out, _, _ = run_generator(codex_present, sup_main, reg(d_rm("antigravity", "rr1", i="RR1", sup=True)))
    record("G-SUP-RM-NOEXEMPT sole superseded reject-remove, gone → fail-closed (superseded no exempt)",
           rc != 0 and "截斷" in out)
    # G-NEWIDS-FAIL:antigravity approved 列全被「新 id」取代(upstream 的 antigravity model id 不在 baseline)→
    #   reappeared_all = mk ∩ raw = 空(新 id 不灌水),且無 reject-remove 覆蓋 → gate (a) FAIL。
    newid_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                  row("codex", "gpt-5.6", 1.25, 10.0)]
    newid_cat = catalog(orm("google/z9", "x", "0.000001", "0.000002"),
                        orm("google/z8", "x", "0.000001", "0.000002"),
                        orm("openai/gpt-5.6", "x", "0.00000125", "0.00001"))
    rc, out, _, _ = run_generator(newid_cat, newid_main, reg())
    record("G-NEWIDS-FAIL new upstream ids replace all approved ids → fail-closed (no reappearance inflation)",
           rc != 0 and "截斷" in out)

    # Sol-4a:schemaVersion: true(Python True == 1)→ reject(嚴格整數)。
    rc, out, _, _ = run_generator(ok_cat, small_main, '{"schemaVersion": true, "dispositions": []}')
    record("G-FAIL schemaVersion bool true → reject (Sol-4a)", rc != 0 and "schemaVersion" in out)

    # Sol-4b:JSON 重複鍵(last-wins 會靜默覆蓋)→ reject。
    rc, out, _, _ = run_generator(ok_cat, small_main,
        '{"schemaVersion":1,"dispositions":[],"dispositions":[{"id":"X","providerId":"codex",'
        '"modelId":"gpt-oss-20b","operation":"hold-modify","fields":["inputPerMillion"]}]}')
    record("G-FAIL duplicate JSON key → reject (Sol-4b)", rc != 0 and "duplicate" in out.lower())

    # Sol-4c:hold fields 重複 → reject(內部矛盾)。
    rc, out, _, _ = run_generator(ok_cat, small_main,
        reg(d_hold("codex", "gpt-oss-20b", ["inputPerMillion", "inputPerMillion"])))
    record("G-FAIL duplicate hold field → reject (Sol-4c)", rc != 0 and "重複" in out)

    # ── round-2 cross-model review 回歸 ──
    # Sol-5:PRICING_RAW_MIRROR 別名到 OUT → fail-closed(未過濾 RAW 不得覆蓋已過濾 generated)。
    rc, out, _, _ = run_generator(ok_cat, small_main, reg(), raw_mirror_alias_out=True)
    record("G-FAIL raw-mirror aliases OUT → fail-closed (Sol-5)",
           rc != 0 and ("別名" in out or "RAW 鏡像" in out))

    # Sol-5 控制:raw-mirror 指到不同路徑 → 正常(filtered 寫 OUT、raw 寫鏡像)。
    rc, out, entries, raw = run_generator(cat, main, registry, raw_mirror=True)
    record("G-RAW-OK raw-mirror distinct path still works (Sol-5 control)",
           rc == 0 and raw is not None and entries is not None)

    # ── round-3b 跨模型審查回歸(grok/Sol/Luna round-3)──
    # grok-4:raw-mirror 為 OUT 的 hard link(resolve() 不辨,samefile 辨)→ fail-closed。
    rc, out, _, _ = run_generator(ok_cat, small_main, reg(), raw_mirror_hardlink_out=True)
    record("G-FAIL raw-mirror hard-link to OUT → fail-closed (grok-4 samefile)",
           rc != 0 and ("別名" in out or "RAW 鏡像" in out))
    # grok-4:raw-mirror 別名到 curated(model-prices.json)→ fail-closed(curated 亦受保護)。
    rc, out, _, _ = run_generator(ok_cat, small_main, reg(), raw_mirror_alias_curated=True)
    record("G-FAIL raw-mirror aliases curated → fail-closed (grok-4 curated protect)",
           rc != 0 and ("別名" in out or "RAW 鏡像" in out))
    # Sol-1:PRICING_MAIN_SNAPSHOT 別名到 OUT(分支 seed 檔)→ fail-closed(baseline 不得來自待產出檔)。
    rc, out, _, _ = run_generator(ok_cat, small_main, reg(), snapshot_alias_out=True)
    record("G-FAIL snapshot aliases OUT → fail-closed (Sol-1)",
           rc != 0 and "別名" in out)
    # grok #3:≥門檻供應商的 approved 列全被新 id 取代(raw 列數不變、交集歸零)→ fail(交集分子)。
    mask_main = [row("antigravity", "a1", 1, 2), row("antigravity", "a2", 1, 2),
                 row("antigravity", "a3", 1, 2), row("antigravity", "a4", 1, 2)]
    mask_cat = catalog(orm("google/new1", "x", "0.000001", "0.000002"), orm("google/new2", "x", "0.000001", "0.000002"),
                       orm("google/new3", "x", "0.000001", "0.000002"), orm("google/new4", "x", "0.000001", "0.000002"))
    rc, out, _, _ = run_generator(mask_cat, mask_main, reg())
    record("G-MASK approved-set replaced by new ids (raw count unchanged) → fail-closed (grok #3 intersection)",
           rc != 0 and "截斷" in out)

    # Sol-4(非標準常數):registry 含 Infinity → reject(Python json 預設接受)。
    rc, out, _, _ = run_generator(ok_cat, small_main,
        '{"schemaVersion":1,"dispositions":[{"id":"X","providerId":"codex","modelId":"gpt-oss-20b",'
        '"operation":"hold-modify","fields":["inputPerMillion"],"auditBaseline":{"inputPerMillion":Infinity}}]}')
    record("G-FAIL non-standard JSON constant Infinity → reject (Sol-4)",
           rc != 0 and ("non-standard" in out or "Infinity" in out))

    # Sol-1(無 stale fallback):env 未設 + 有 dispositions → fail-closed(不得綁 stale previous)。
    rc, out, _, _ = run_generator(bind_cat, bind_main,
        reg(d_hold("antigravity", "gemma-3-27b-it", ["inputPerMillion"])),
        previous_seed=bind_prev, set_snapshot=False)
    record("G-FAIL env unset + dispositions → fail-closed, no stale-previous bind (Sol-1)",
           rc != 0 and "stale previous" in out)

    # grok round-2:PRICING_MAIN_SNAPSHOT 設為空字串(truthiness 繞過)→ 以 in os.environ 判定
    #   為「已設定」→ fail-closed,即使無 dispositions(不得靜默走無 baseline 路徑)。
    rc, out, _, _ = run_generator(bind_cat, bind_main, reg(), previous_seed=bind_prev, snapshot_literal="")
    record("G-FAIL snapshot='' empty-string treated as set → fail-closed (grok r2)",
           rc != 0 and "fail-closed" in out)

    # grok round-2:CI(GITHUB_ACTIONS=true)下 snapshot 變數缺失 → fail-closed(CI 必備快照)。
    rc, out, _, _ = run_generator(bind_cat, bind_main, reg(), previous_seed=bind_prev,
                                  set_snapshot=False, ci=True)
    record("G-FAIL CI + snapshot absent → fail-closed (grok r2)",
           rc != 0 and "fail-closed" in out)

    # grok round-2 控制:本機(非 CI)+ 變數缺失 + 無 dispositions → 仍可產出(local raw)。
    rc, out, entries, _ = run_generator(bind_cat, bind_main, reg(), set_snapshot=False)
    record("G-LOCAL no-CI + snapshot absent + no dispositions → PASS (grok r2 control)",
           rc == 0 and entries is not None)


# ════════════════════════════════════════════════════════════════════════════
# VALIDATOR 測試
# ════════════════════════════════════════════════════════════════════════════
def val_tests():
    print("validator:")
    base_gen = json.loads((TESTDATA / "main-baseline.json").read_text())
    registry = json.loads(REGISTRY_SRC.read_text())

    # V1:乾淨候選(= base),base 有 registry → 強制啟用 → PASS
    rc, out = run_validator(base_gen, registry, base_gen, registry)
    record("V1 clean candidate passes (enforcement active)", rc == 0 and "+dispositions" in out, out[-200:])

    # V2:引入被拒新增(neon,base 無)→ FAIL
    cand = base_gen + [row("antigravity", "gemini-4-neon", 3.0, 15.0)]
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V2 reject-add introduced → FAIL", rc != 0 and "reject-add 違規" in out)

    # V3:hold 欄位被改(gemma-3-27b-it input 0.08→0.2)→ FAIL
    cand = [dict(e) for e in base_gen]
    for e in cand:
        if e["modelId"] == "gemma-3-27b-it":
            e["inputPerMillion"] = 0.2
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V3 hold-modify field changed → FAIL", rc != 0 and "hold-modify 違規" in out)

    # V4:reject-remove 列被移除(grok-build-0.1)→ FAIL
    cand = [e for e in base_gen if e["modelId"] != "grok-build-0.1"]
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V4 reject-remove row dropped → FAIL", rc != 0 and "reject-remove 違規" in out)

    # V5:未註冊列被移除(gpt-5.6,D2)→ FAIL
    cand = [e for e in base_gen if e["modelId"] != "gpt-5.6"]
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V5 unregistered row dropped (D2) → FAIL", rc != 0 and "未授權的移除" in out)

    # V6:bootstrap — base 無 registry。base 強制跳過(inactive),但「新引入的工作樹政策」會對不變 catalog
    #   驗證相容性(Gate 3:registry 引入須與既有 approved catalog 相容)→ PASS,scope "+policy"(非 "+dispositions")。
    rc, out = run_validator(base_gen, None, base_gen, registry)
    record("V6 bootstrap (base no registry) → base skipped, worktree policy validated → PASS (+policy)",
           rc == 0 and "bootstrap" in out and "+policy" in out and "+dispositions" not in out)

    # V7:繞過 — 候選把工作樹 registry 的 X1 移除 + 加 neon;base registry 仍擋 → FAIL
    reg_no_x1 = {"schemaVersion": 1, "dispositions": [d for d in registry["dispositions"] if d["id"] != "X1"]}
    cand = base_gen + [row("antigravity", "gemini-4-neon", 3.0, 15.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_no_x1)
    record("V7 bypass (candidate weakens registry) → base enforces → FAIL",
           rc != 0 and "reject-add 違規" in out)

    # V8:base registry 壞損 → fail-closed
    rc, out = run_validator(base_gen, "{ not json", base_gen, registry)
    record("V8 malformed base registry → fail-closed", rc != 0)

    # V9:合法空 base registry → 無 per-disp 強制,但 D2 移除檢查仍在(移除一列 → FAIL)
    cand = [e for e in base_gen if e["modelId"] != "gpt-5.6"]
    rc, out = run_validator(base_gen, reg(), cand, reg())
    record("V9 empty registry still enforces D2 removal → FAIL", rc != 0 and "未授權的移除" in out)

    # V9b:合法空 base registry + 乾淨候選 → PASS
    rc, out = run_validator(base_gen, reg(), base_gen, reg())
    record("V9b empty registry clean candidate → PASS", rc == 0)

    # V10:工作樹 registry 為 symlink → FAIL(lint)
    rc, out = run_validator(base_gen, registry, base_gen, None, cand_registry_symlink="/etc/hosts")
    record("V10 worktree registry symlink → FAIL (lint)", rc != 0 and "symlink" in out)

    # V11:工作樹 registry 壞損 → FAIL(lint)
    rc, out = run_validator(base_gen, registry, base_gen, "{ not json")
    record("V11 worktree registry malformed → FAIL (lint)", rc != 0)

    # V12:D1 不相容 — base registry hold 目標不在 base generated → FAIL
    base_gen_missing = [e for e in base_gen if e["modelId"] != "gpt-oss-120b"]
    rc, out = run_validator(base_gen_missing, registry, base_gen_missing, registry)
    record("V12 D1 incompatible (hold target absent from base generated) → FAIL",
           rc != 0 and "不相容" in out)

    # V13:hold 的範圍外欄位變動 → 非違規(PASS)
    cand = [dict(e) for e in base_gen]
    for e in cand:
        if e["modelId"] == "gpt-oss-120b":
            e["cacheWrite5mPerMillion"] = 0.1  # 範圍外
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V13 out-of-scope field change on held row → not a violation (PASS)", rc == 0, out[-200:])

    # ── round-1 cross-model review 回歸(validator 側)──
    # Finding 1:base 有 registry,工作樹刪掉 registry → FAIL(封死刪除/永久停用強制)。
    rc, out = run_validator(base_gen, registry, base_gen, None)
    record("V-DEL worktree registry deleted (base has it) → FAIL (Finding 1)",
           rc != 0 and "必備檔" in out)

    # Finding 4:base ref 不可讀/git 失敗 → fail-closed(不得誤當 bootstrap 略過)。
    rc, out = run_validator(base_gen, registry, base_gen, registry,
                            base_ref="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
    record("V-BADREF unreadable base ref → fail-closed (Finding 4)",
           rc != 0 and "無法解析" in out)

    # Sol-4a:base registry schemaVersion: true → fail-closed。
    rc, out = run_validator(base_gen, '{"schemaVersion": true, "dispositions": []}', base_gen, registry)
    record("V-SCHEMA-BOOL base registry schemaVersion bool → fail-closed (Sol-4a)",
           rc != 0 and "schemaVersion" in out)

    # Sol-4b:base registry 重複 JSON 鍵 → fail-closed。
    rc, out = run_validator(base_gen, '{"schemaVersion":1,"dispositions":[],"dispositions":[]}',
                            base_gen, registry)
    record("V-DUPKEY base registry duplicate JSON key → fail-closed (Sol-4b)",
           rc != 0 and "duplicate" in out.lower())

    # Sol-4(非標準常數):base registry 含 Infinity → fail-closed。
    rc, out = run_validator(base_gen,
        '{"schemaVersion":1,"dispositions":[{"id":"X","providerId":"codex","modelId":"gpt-oss-20b",'
        '"operation":"hold-modify","fields":["inputPerMillion"],"auditBaseline":{"x":Infinity}}]}',
        base_gen, registry)
    record("V-CONST base registry non-standard JSON constant → fail-closed (Sol-4)",
           rc != 0 and ("non-standard" in out or "Infinity" in out))

    # Finding 5:held 欄位在 base 為 absent,候選新增該欄 → FAIL(存在性比對,非只比值)。
    #   以 gpt-oss-20b 持有 cacheWrite5mPerMillion(base 無此欄);候選加上 → 違規。
    reg_absent = reg(d_hold("codex", "gpt-oss-20b", ["cacheWrite5mPerMillion"]))
    cand = [dict(e) for e in base_gen]
    for e in cand:
        if e["modelId"] == "gpt-oss-20b":
            e["cacheWrite5mPerMillion"] = 0.5  # base 無 → 候選新增(absent → present)
    rc, out = run_validator(base_gen, reg_absent, cand, reg_absent)
    record("V-HOLD-PRESENCE held-absent field added by candidate → FAIL (Finding 5)",
           rc != 0 and "hold-modify 違規" in out)

    # ── round-3b 跨模型審查回歸(validator 側)──
    # grok-2:候選 generated 含重複 (providerId, modelId) 列 → fail-closed。由 parse_entries 的
    #   「重複條目」檢查攔下(先於 enforce_dispositions 的 last-wins 索引;已確認為既有 gate,非新增),
    #   故 grok-2 所慮的「重複經 last-wins 漏驗」不可達。此測試鎖定該既有防禦。
    dup_cand = base_gen + [row("codex", "gpt-5.6", 1.25, 10.0)]  # gpt-5.6 已在 base_gen → 重複鍵
    rc, out = run_validator(base_gen, registry, dup_cand, registry)
    record("V-DUPROW candidate duplicate (providerId,modelId) → fail-closed (parse_entries; grok-2 defended)",
           rc != 0 and "重複" in out)
    # grok-3:held 價格欄被改成 JSON bool → fail-closed。schema 閘門(is_finite_number 排除 bool)先攔;
    #   _held_eq(bool≠數值)為跨閘門防禦(hold 欄皆為數值型價格欄,故 _held_eq 實務上不可達)。
    cand = [dict(e) for e in base_gen]
    for e in cand:
        if e["modelId"] == "gemma-3-27b-it":
            e["inputPerMillion"] = True  # bool 冒充 held 值 0.08(Python True == 1)
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V-HOLD-BOOL bool in held price field → fail-closed (grok-3; schema gate defends)", rc != 0)

    # ── remediation:D1 reject-add conflict / supersession(validator 側;Gate 2)──────────────
    # V-ADD-CONFLICT:base registry 的 active reject-add 目標存在於 base generated → conflict,fail-closed。
    reg_conflict = reg(d_add("codex", "gpt-oss-20b"))  # gpt-oss-20b 在 base_gen
    rc, out = run_validator(base_gen, reg_conflict, base_gen, reg_conflict)
    record("V-ADD-CONFLICT active reject-add present-in-base → fail-closed conflict (Gate 2)",
           rc != 0 and "conflict" in out)
    # V-ADD-SUPERSEDED:同上但標記 superseded → inactive → 不觸發 conflict → PASS(顯式解除)。
    reg_sup = reg(d_add("codex", "gpt-oss-20b", sup=True))
    rc, out = run_validator(base_gen, reg_sup, base_gen, reg_sup)
    record("V-ADD-SUPERSEDED superseded reject-add present-in-base → PASS (explicit release)", rc == 0)

    # ── remediation:B2 — D2 no-unauthorized-removal 獨立於 registry active ─────────────────
    # V-BOOT-D2-REMOVE:base 無 registry(bootstrap)+ 工作樹空 registry(政策語意不變,非 bundling)+ 候選移除
    #   一列。base 強制 inactive,但 D2 移除檢查獨立執行 → FAIL(B2 核心:bootstrap 窗口不得略過 D2)。
    cand = [e for e in base_gen if e["modelId"] != "gpt-5.6"]
    rc, out = run_validator(base_gen, None, cand, reg())
    record("V-BOOT-D2-REMOVE base registry absent → D2 removal still enforced → FAIL (B2 decoupled)",
           rc != 0 and "未授權的移除" in out)
    # V-BOOT-BUNDLE:bootstrap 引入 registry 同時變更 catalog(加一列)→ B1 分離違規(policy+catalog 同 PR)。
    cand = base_gen + [row("codex", "gpt-6-fresh", 2.0, 8.0)]
    rc, out = run_validator(base_gen, None, cand, registry)
    record("V-BOOT-BUNDLE bootstrap registry intro + catalog change → bundling FAIL (B1)",
           rc != 0 and "分離" in out)

    # ── remediation:B1 separation(policy vs catalog 不得同 PR;Gate 1)─────────────────────
    # V-SEP-B1-REPRO:重現 B1 —— 工作樹「新增」一條 reject-add(base 無)+ 同 PR 於 catalog 引入該列。
    #   base-ref 政策看不到此新 disposition(base 無 → 舊設計 PASS = B1 漏洞);分離閘門以 policy+catalog
    #   同時變更 → bundling FAIL(重現案現在以正確理由失敗)。
    reg_evil = {"schemaVersion": 1, "dispositions": registry["dispositions"] +
                [d_add("antigravity", "evil-model", i="XEVIL")]}
    cand = base_gen + [row("antigravity", "evil-model", 9.0, 9.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_evil)
    record("V-SEP-B1-REPRO new worktree disposition + contradicting catalog (one PR) → bundling FAIL (Gate 1)",
           rc != 0 and "分離" in out)
    # V-SEP-BUNDLE:policy 變更(新增相容 disposition)+ catalog 變更(加一列)同 PR → bundling FAIL。
    reg_plus = {"schemaVersion": 1, "dispositions": registry["dispositions"] +
                [d_hold("codex", "gpt-5.6", ["inputPerMillion"], i="XNEW")]}
    cand = base_gen + [row("codex", "gpt-6-fresh", 2.0, 8.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_plus)
    record("V-SEP-BUNDLE policy change + catalog change in one PR → bundling FAIL (B1)",
           rc != 0 and "分離" in out)
    # V-SEP-POLICY-ONLY:純 policy PR(新增相容 disposition,catalog 不變)→ PASS(對不變 catalog 驗證新政策)。
    reg_plus_ok = {"schemaVersion": 1, "dispositions": registry["dispositions"] +
                   [d_hold("codex", "gpt-5.6", ["inputPerMillion"], i="XOK")]}
    rc, out = run_validator(base_gen, registry, base_gen, reg_plus_ok)
    record("V-SEP-POLICY-ONLY compatible policy-only PR (catalog unchanged) → PASS (+policy)",
           rc == 0 and "+policy" in out)
    # V-SEP-POLICY-INCOMPAT:純 policy PR 但新 disposition 不相容(hold 目標不在 catalog)→ FAIL(D1)。
    reg_bad = {"schemaVersion": 1, "dispositions": registry["dispositions"] +
               [d_hold("codex", "ghost-model", ["inputPerMillion"], i="XGHOST")]}
    rc, out = run_validator(base_gen, registry, base_gen, reg_bad)
    record("V-SEP-POLICY-INCOMPAT policy-only PR with incompatible disposition (target absent) → FAIL (D1)",
           rc != 0 and "不相容" in out)
    # V-SEP-CATALOG-ONLY:純 catalog PR(policy 不變,加一條未受規範新列)→ PASS。
    cand = base_gen + [row("codex", "gpt-6-fresh", 2.0, 8.0)]
    rc, out = run_validator(base_gen, registry, cand, registry)
    record("V-SEP-CATALOG-ONLY catalog-only PR (new unregulated row, policy unchanged) → PASS", rc == 0)

    # ── remediation round-2(cross-model review):policy 簽章不變性(Sol#2/#3)──────────────
    # V-SIG-HOLD-ORDER:僅「重排」hold 欄位(語意集合不變)+ catalog 變更 → 非 policy change → catalog-PR → PASS。
    #   (簽章若用有序 tuple 會誤判成 policy change → false bundling;此測鎖定 frozenset 正規化。)
    reg_reorder = json.loads(json.dumps(registry))
    for d in reg_reorder["dispositions"]:
        if d.get("operation") == "hold-modify":
            d["fields"] = list(reversed(d["fields"]))
    cand = base_gen + [row("codex", "gpt-6-fresh", 2.0, 8.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_reorder)
    record("V-SIG-HOLD-ORDER hold-field reorder is not a policy change (+catalog) → PASS not bundling", rc == 0)
    # V-SIG-DISP-ORDER:重排 disposition 順序 → 非 policy change(frozenset)→ PASS。
    reg_disp_reorder = {"schemaVersion": 1, "dispositions": list(reversed(registry["dispositions"]))}
    cand = base_gen + [row("codex", "gpt-6-fresh2", 2.0, 8.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_disp_reorder)
    record("V-SIG-DISP-ORDER disposition reorder is not a policy change (+catalog) → PASS", rc == 0)
    # V-SIG-AUDIT-INVARIANT:僅變更審計欄(_comment / evidence)+ catalog 變更 → 非 policy change → PASS。
    reg_audit = json.loads(json.dumps(registry))
    reg_audit["_comment"] = "CHANGED COMMENT (audit only)"
    for d in reg_audit["dispositions"]:
        if d["id"] == "X3":
            d["evidence"] = "CHANGED EVIDENCE TEXT (audit only)"
    cand = base_gen + [row("codex", "gpt-6-fresh3", 2.0, 8.0)]
    rc, out = run_validator(base_gen, registry, cand, reg_audit)
    record("V-SIG-AUDIT-INVARIANT _comment/evidence change is not a policy change (+catalog) → PASS", rc == 0)

    # ── remediation round-2:base generated absent(「首次 catalog 引入」)仍驗證 worktree 政策相容性(Luna#2)──
    # V-ABSENT-GEN-INCOMPAT:base 無 generated + worktree registry 的 hold 目標不在候選 catalog → FAIL(相容性)。
    rc, out = run_validator(None, None, base_gen, reg(d_hold("codex", "ghost-model", ["inputPerMillion"])))
    record("V-ABSENT-GEN-INCOMPAT base generated absent + registry incompatible with candidate catalog → FAIL",
           rc != 0 and "不相容" in out)
    # V-ABSENT-GEN-OK(控制):base 無 generated + 與候選 catalog 相容的 registry → PASS。
    rc, out = run_validator(None, None, base_gen, registry)
    record("V-ABSENT-GEN-OK base generated absent + registry compatible with candidate catalog → PASS",
           rc == 0 and "首次引入" in out)

    # ── Gate 3 B-A:不一致 base —— base 有 owner registry 但缺 generated catalog ───────────────────────
    # V-INCOHERENT-BASE:base registry 存在卻無 base generated ⇒ 政策宣告無可綁定基準 → fail-closed,
    #   不得當「首次引入」靜默略過強制(對照 V-ABSENT-GEN-OK:registry 亦缺席才是真正首次引入 → PASS)。
    rc, out = run_validator(None, registry, base_gen, registry)
    record("V-INCOHERENT-BASE base registry present + base generated absent → fail-closed (incoherent, not first-intro)",
           rc != 0 and "不一致" in out)

    # ── Gate 3 B-B2:bootstrap registry 檔案引入(即使語意空)須與 catalog 變更分離 ──────────────────
    # V-BOOT-EMPTY-OK(控制=B-B1):base 無 registry + 候選引入「空」registry + catalog 不變 → PASS
    #   (存在性變更但無 catalog 變更 ⇒ 非 bundling;空簽章 ⇒ 不觸發 active 強制)。
    rc, out = run_validator(base_gen, None, base_gen, reg())
    record("V-BOOT-EMPTY-OK empty registry intro + catalog unchanged → PASS (presence alone, no bundling)",
           rc == 0)
    # V-BOOT-EMPTY-BUNDLE(B-B2):base 無 registry + 候選引入「空」registry + 同 PR 變更 catalog(加一列)→
    #   FAIL(B1 分離:registry 檔案存在性為獨立於 active-policy 簽章的政策面變更,不得與 catalog 同 PR)。
    cand_changed = base_gen + [row("codex", "gpt-6-new", 2.0, 8.0)]
    rc, out = run_validator(base_gen, None, cand_changed, reg())
    record("V-BOOT-EMPTY-BUNDLE empty registry intro + catalog change → bundling FAIL (B1 presence-sensitive)",
           rc != 0 and "分離" in out)


def main():
    print("=== #149-A owner disposition deterministic tests ===")
    gen_tests()
    val_tests()
    passed = sum(1 for _, ok, _ in results if ok)
    total = len(results)
    print(f"\n{'=' * 60}\n{passed}/{total} passed")
    if passed != total:
        print("FAILURES:")
        for name, ok, detail in results:
            if not ok:
                print(f"  ✗ {name}  {detail}")
        sys.exit(1)
    print("ALL PASS")


if __name__ == "__main__":
    main()
