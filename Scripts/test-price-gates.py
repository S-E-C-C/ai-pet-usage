#!/usr/bin/env python3
"""In-repo regression tests for the pricing schema, drift, and updater gates.

Run with ``python3 Scripts/test-price-gates.py``.  Every case prints one
``PASS|FAIL|XFAIL`` line; XFAIL is non-fatal and XPASS is fatal.

Covered here (not duplicated from test-pricing-dispositions.py): price bools,
underflow/signed zero, non-finite and oversized updater prices, malformed
pricing, drift boundaries, allowlist provenance/expiry/invalid entries and
symlink lint, plus updater zero-diff and provenance normalization.  The other
suite already covers owner-disposition enforcement, duplicate/schema-constant
handling, disposition symlink lint, and updater snapshot/disposition safety.

NOT COVERED locally: GitHub-only fork PRs from an identically named
``chore/pricing-auto`` branch, and reconciliation of closing pull requests.
No test in this file contacts the real network; updater tests always pass a
local catalog path.
"""
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VALIDATOR = ROOT / "Scripts/validate-price-list.py"
UPDATER = ROOT / "Scripts/update-price-list.py"
CURATED = "Sources/UsageCore/Resources/model-prices.json"
GENERATED = "Sources/UsageCore/Resources/model-prices-generated.json"
ALLOWLIST = "Scripts/pricing-drift-allowlist.json"
DISPOSITIONS = "Scripts/pricing-owner-dispositions.json"
TIMEOUT = 60


def run(args, cwd, env):
    """Run one real subprocess, returning (returncode, combined output)."""
    try:
        p = subprocess.run(args, cwd=cwd, env=env, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           timeout=TIMEOUT)
        return p.returncode, p.stdout
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout or ""
        if isinstance(out, bytes):  # TimeoutExpired keeps bytes even with text=True
            out = out.decode("utf-8", "replace")
        return 124, out + "\nTIMEOUT after 60 seconds"


def clean_env(home):
    env = dict(os.environ)
    for key in list(env):
        if key.startswith("GIT_"):
            del env[key]
    env["HOME"] = str(home)
    env.pop("PRICING_MAIN_SNAPSHOT", None)
    env.pop("PRICING_RAW_MIRROR", None)
    env.pop("GITHUB_ACTIONS", None)
    return env


def write(root, rel, text):
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def entry(model="m", price="1", provider="codex"):
    return (f'{{"providerId":"{provider}","modelId":"{model}",'
            f'"inputPerMillion":{price},"outputPerMillion":{price}}}')


def entry_prices(model="m", input_price="1", output_price="1", provider="codex"):
    return (f'{{"providerId":"{provider}","modelId":"{model}",'
            f'"inputPerMillion":{input_price},"outputPerMillion":{output_price}}}')


def array(entries):
    return "[" + ",".join(entries) + "]"


def git(repo, env, *args):
    return run(["git", *args], repo, env)


def validator_case(candidate, base=None, base_allowlist=None,
                   candidate_allowlist=None, allowlist_symlink=False,
                   dispositions=None):
    with tempfile.TemporaryDirectory(prefix="price-gate-val-") as td:
        repo = Path(td) / "repo"
        home = Path(td) / "home"
        repo.mkdir()
        home.mkdir()
        env = clean_env(home)
        write(repo, "Scripts/validate-price-list.py", VALIDATOR.read_text())
        if base is not None:
            write(repo, DISPOSITIONS, dispositions or '{"schemaVersion":1,"dispositions":[]}')
        curated = array([entry("curated", "1", "claude-code")])
        write(repo, CURATED, curated)
        if base is not None:
            write(repo, GENERATED, base)
        if base_allowlist is not None:
            write(repo, ALLOWLIST, base_allowlist)
        rc, out = git(repo, env, "init", "-q", "-b", "main")
        if rc:
            return rc, out
        rc, out = git(repo, env, "add", "-A")
        if rc:
            return rc, out
        rc, out = git(repo, env, "-c", "user.name=t", "-c",
                      "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                      "-c", "core.hooksPath=/dev/null", "commit", "-qm", "base")
        if rc:
            return rc, out
        base_ref = git(repo, env, "rev-parse", "HEAD")[1].strip()
        write(repo, GENERATED, candidate)
        write(repo, DISPOSITIONS, dispositions or '{"schemaVersion":1,"dispositions":[]}')
        al = repo / ALLOWLIST
        if al.exists() or al.is_symlink():
            al.unlink()
        if allowlist_symlink:
            target = repo / "allowlist-target.json"
            target.write_text(candidate_allowlist or "[]")
            al.symlink_to(target)
        elif candidate_allowlist is not None:
            write(repo, ALLOWLIST, candidate_allowlist)
        return run([sys.executable, "Scripts/validate-price-list.py",
                    "--base", base_ref], repo, env)


def drift_function_case(base, candidate):
    """Run the validator's real drift gate without unrelated D2 removal policy."""
    code = (
        "import importlib.util, sys\n"
        "spec = importlib.util.spec_from_file_location('validator', %r)\n"
        "v = importlib.util.module_from_spec(spec); spec.loader.exec_module(v)\n"
        "v.failures = []\n"
        "v.drift_gates(%r, %r, {})\n"
        "print('\\n'.join(v.failures))\n"
        "sys.exit(1 if v.failures else 0)\n"
    ) % (str(VALIDATOR), json.loads(base), json.loads(candidate))
    return run([sys.executable, "-c", code], ROOT, clean_env(ROOT / ".test-home"))


def updater_case(catalog_text, previous=None, main_snapshot=None):
    with tempfile.TemporaryDirectory(prefix="price-gate-gen-") as td:
        root = Path(td)
        (root / "Scripts").mkdir()
        (root / "Sources/UsageCore/Resources").mkdir(parents=True)
        shutil.copy2(UPDATER, root / "Scripts/update-price-list.py")
        write(root, DISPOSITIONS, '{"schemaVersion":1,"dispositions":[]}')
        write(root, "catalog.json", catalog_text)
        out = root / GENERATED
        if previous is not None:
            write(root, GENERATED, previous)
        env = clean_env(root / "home")
        (root / "home").mkdir()
        if main_snapshot is not None:
            write(root, "main.json", main_snapshot)
            env["PRICING_MAIN_SNAPSHOT"] = str(root / "main.json")
        before = out.read_bytes() if out.exists() else None
        rc, text = run([sys.executable, "Scripts/update-price-list.py",
                        "catalog.json"], root, env)
        after = out.read_bytes() if out.exists() else None
        return rc, text, before, after, (json.loads(after) if rc == 0 and after else None)


def catalog_with(prompt, completion=None):
    completion = prompt if completion is None else completion
    return ('{"data":[{"id":"openai/m","name":"m","pricing":{"prompt":'
            + prompt + ',"completion":' + completion + '}}]}')


def check(name, expected, actual, detail=""):
    ok = actual == expected
    print(f"{'PASS' if ok else 'FAIL'} {name}" + (f" — {detail}" if not ok else ""))
    return ok


def expected_failure(name, expected, actual, detail):
    if actual == expected:
        print(f"XPASS {name} — expected failure now passes")
        return False
    print(f"XFAIL {name} — {detail}")
    return True


def main():
    results = []
    failures = 0

    def val(name, should_pass, **kwargs):
        nonlocal failures
        rc, out = validator_case(**kwargs)
        ok = (rc == 0) == should_pass
        if not should_pass and ("Traceback" in out or rc == 124):
            ok = False
        results.append(ok)
        if not ok:
            failures += 1
        print(f"{'PASS' if ok else 'FAIL'} {name}")

    def gen(name, should_pass, catalog, **kwargs):
        nonlocal failures
        rc, out, _, _, _ = updater_case(catalog, **kwargs)
        ok = (rc == 0) == should_pass
        if not should_pass and ("Traceback" in out or rc == 124):
            ok = False
        results.append(ok)
        if not ok:
            failures += 1
        print(f"{'PASS' if ok else 'FAIL'} {name}")

    # Validator schema: bool is not a numeric price. Existing disposition tests
    # do not exercise the ordinary pricing schema gate with a bool.
    val("validator-bool-price-rejected", False,
        base=array([entry()]), candidate=array([entry(price="true")]))

    # Update per_million: both raw JSON tokens and strings are intentional.
    special_cases = [
        ("negative-underflow-raw", "-1e-400", False),
        ("negative-underflow-string", '"-1e-400"', False),
        ("negative-zero-raw", "-0.0", False),
        ("negative-zero-string", '"-0.0"', False),
        ("positive-underflow-raw", "1e-400", False),
        ("positive-underflow-string", '"1e-400"', False),
        ("nan-raw", "NaN", False),
        ("nan-string", '"NaN"', False),
        ("infinity-raw", "Infinity", False),
        ("infinity-string", '"Infinity"', False),
        ("huge-int-raw", "1" + "0" * 400, False),
        ("huge-int-string", '"' + "1" + "0" * 400 + '"', False),
        ("malformed-string", '"not-a-number"', False),
        ("malformed-null", "null", False),
        ("bool-raw", "true", False),
        ("bool-string", '"true"', False),
    ]
    for name, token, should_pass in special_cases:
        rc, out, before, after, entries = updater_case(catalog_with(token))
        ok = (rc == 0) == should_pass
        if not should_pass and ("Traceback" in out or rc == 124):
            ok = False
        if name.startswith("positive-underflow") and after is not None:
            emitted = entries or []
            prices = [e.get(field) for e in emitted for field in
                      ("inputPerMillion", "outputPerMillion") if field in e]
            ok = ok and all(price != 0 for price in prices)
        results.append(ok)
        if not ok:
            failures += 1
        print(f"{'PASS' if ok else 'FAIL'} updater-{name}")

    # Drift count boundaries: exactly 25 is allowed; 26 is rejected in either direction.
    base_one = array([entry("base")])
    plus25 = array([entry("base")] + [entry(f"add{i}") for i in range(25)])
    plus26 = array([entry("base")] + [entry(f"add{i}") for i in range(26)])
    minus25 = array([entry(f"keep{i}") for i in range(25)] + [entry("gone")])
    minus25_head = array([entry("keep0")])
    minus26 = array([entry(f"keep{i}") for i in range(26)] + [entry("gone")])
    minus26_head = array([entry("keep0")])
    val("drift-count-plus-25-passes", True, base=base_one, candidate=plus25)
    val("drift-count-plus-26-fails", False, base=base_one, candidate=plus26)
    rc, out = drift_function_case(minus25, minus25_head)
    ok = rc == 0
    results.append(ok)
    if not ok:
        failures += 1
    print(f"{'PASS' if ok else 'FAIL'} drift-count-minus-25-passes")
    rc, out = drift_function_case(minus26, minus26_head)
    ok = rc != 0 and "generated: 條目數變化 -26 超過 ±25" in out
    results.append(ok)
    if not ok:
        failures += 1
    print(f"{'PASS' if ok else 'FAIL'} drift-count-minus-26-fails")

    def ratio_case(name, old, new, should_pass):
        val(name, should_pass, base=array([entry(price=str(old))]),
            candidate=array([entry(price=str(new))]))
    ratio_case("drift-ratio-up-exact-5-passes", 1, 5, True)
    ratio_case("drift-ratio-up-5.01-fails", 1, 5.01, False)
    ratio_case("drift-ratio-down-exact-5-passes", 5, 1, True)
    ratio_case("drift-ratio-down-5.01-fails", 5.01, 1, False)
    ratio_case("drift-base-zero-skips", 0, 5, True)
    ratio_case("drift-head-zero-skips", 5, 0, True)
    val("drift-base-file-absent-skips", True, base=None, candidate=base_one)

    today = datetime.datetime.now(datetime.timezone.utc).date()
    valid_allow = ('[{"providerId":"codex","modelId":"m","field":"inputPerMillion",'
                   '"maxRatio":10,"expires":"' +
                   (today + datetime.timedelta(days=1)).isoformat() +
                   '","reason":"test"}]')
    changed = array([entry_prices(input_price="10", output_price="1")])
    val("allowlist-same-pr-injection-not-applied", False,
        base=array([entry(price="1")]), candidate=changed,
        candidate_allowlist=valid_allow)
    val("allowlist-base-waiver-passes", True,
        base=array([entry(price="1")]), candidate=changed,
        base_allowlist=valid_allow)
    expired = valid_allow.replace((today + datetime.timedelta(days=1)).isoformat(),
                                  (today - datetime.timedelta(days=1)).isoformat())
    val("allowlist-expired-fails-closed", False, base=array([entry(price="1")]),
        candidate=changed, base_allowlist=expired)
    for label, ratio in [("nan", "NaN"), ("infinity", "Infinity"),
                         ("huge-int", "1" + "0" * 400)]:
        bad = ('[{"providerId":"codex","modelId":"m","field":"inputPerMillion",'
               f'"maxRatio":{ratio},"expires":"{(today + datetime.timedelta(days=1)).isoformat()}",'
               '"reason":"bad"}]')
        rc, out = validator_case(base=array([entry(price="1")]), candidate=changed,
                                 base_allowlist=bad)
        displayed = {"nan": "nan", "infinity": "inf", "huge-int": "1" + "0" * 400}[label]
        note = (f"note: allowlist[0] (m): maxRatio 必須為有限正數,得到 {displayed},"
                "略過該例外(嚴格模式)")
        ok = rc != 0 and note in out and "Traceback" not in out and rc != 124
        results.append(ok)
        if not ok:
            failures += 1
        print(f"{'PASS' if ok else 'FAIL'} allowlist-{label}-ignored-with-note")
    for label, fragment in [("string", '"nope"'), ("null", "null"), ("missing", None)]:
        max_part = '"maxRatio":' + fragment + ',' if fragment is not None else ''
        malformed = ('[{"providerId":"codex","modelId":"m","field":"inputPerMillion",'
                     + max_part + f'"expires":"{(today + datetime.timedelta(days=1)).isoformat()}",'
                     '"reason":"bad"}]')
        rc, out = validator_case(base=array([entry(price="1")]), candidate=changed,
                                 base_allowlist=malformed)
        ok = rc != 0 and "Traceback" not in out and rc != 124
        results.append(ok)
        if not ok:
            failures += 1
        print(f"{'PASS' if ok else 'FAIL'} allowlist-malformed-maxRatio-{label}")
    symlink_target = valid_allow
    rc, out = validator_case(base=array([entry(price="1")]), candidate=changed,
                             allowlist_symlink=True, candidate_allowlist=symlink_target)
    ok = rc != 0 and "allowlist: 不得為 symlink(git 儲存連結目標路徑,非檔案內容)" in out
    results.append(ok)
    if not ok:
        failures += 1
    print(f"{'PASS' if ok else 'FAIL'} allowlist-worktree-symlink-rejected")

    old = json.dumps([{
        "providerId": "codex", "modelId": "m", "displayName": "m",
        "inputPerMillion": 1.0, "outputPerMillion": 1.0,
        "currency": "USD", "effectiveFrom": "2024-02-03",
        "source": "first-seen", "userOverride": False,
    }], indent=2) + "\n"
    rc, out, before, after, _ = updater_case(catalog_with("0.000001"),
                                             previous=old, main_snapshot=old)
    ok = rc == 0 and before == after
    results.append(ok)
    if not ok:
        failures += 1
    print(f"{'PASS' if ok else 'FAIL'} updater-zero-diff-no-change")
    # The updater preserves previous provenance when prices are unchanged and no
    # approved-main snapshot is supplied.
    dated = ('[{"providerId":"codex","modelId":"m","inputPerMillion":1.0,'
             '"outputPerMillion":1.0,"effectiveFrom":"2024-02-03",'
             '"source":"first-seen","currency":"USD","userOverride":false}]')
    rc, _, _, _, entries = updater_case(catalog_with("0.000001"), previous=dated)
    preserved = bool(entries and entries[0]["effectiveFrom"] == "2024-02-03" and
                     entries[0]["source"] == "first-seen")
    results.append(rc == 0 and preserved)
    if not (rc == 0 and preserved):
        failures += 1
    print(f"{'PASS' if rc == 0 and preserved else 'FAIL'} updater-first-seen-date-preserved")
    main_row = ('[{"providerId":"codex","modelId":"m","inputPerMillion":1.0,'
                '"outputPerMillion":1.0,"effectiveFrom":"2023-01-01",'
                '"source":"main-snapshot","currency":"USD","userOverride":false}]')
    previous_changed = ('[{"providerId":"codex","modelId":"m","inputPerMillion":2.0,'
                         '"outputPerMillion":2.0,"effectiveFrom":"2025-01-01",'
                         '"source":"stale-branch","currency":"USD","userOverride":false}]')
    rc, _, _, _, entries = updater_case(catalog_with("0.000001"),
                                        previous=previous_changed, main_snapshot=main_row)
    reverted = bool(entries and entries[0]["effectiveFrom"] == "2023-01-01" and
                    entries[0]["source"] == "main-snapshot")
    results.append(rc == 0 and reverted)
    if not (rc == 0 and reverted):
        failures += 1
    print(f"{'PASS' if rc == 0 and reverted else 'FAIL'} updater-revert-normalizes-to-main-snapshot")

    # Keep this explicit pre-registration hook visible for any current-script
    # mismatch: expected failures do not hide a changed gate contract.
    _ = expected_failure
    print(f"SUMMARY — {sum(results)}/{len(results)} passed; {failures} FAIL; 0 XFAIL; 0 XPASS")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
