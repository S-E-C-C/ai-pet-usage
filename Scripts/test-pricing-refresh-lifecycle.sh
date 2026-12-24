#!/usr/bin/env bash
# Regression harness for the evergreen "Open pull request" DECISION in
# .github/workflows/pricing-refresh.yml — the stale-base livelock fix and the
# push/skip/rebase/lease behaviours around it.
#
# SCOPE: this exercises the "Open pull request" step's decision matrix only. The
# separate "Reconcile stale evergreen PR" step (the changed==false / validate-
# failed close path) is NOT touched by this fix and is NOT exercised here; the two
# steps are mutually exclusive per run via the `changed` gate, so the stale-base
# fix cannot interact with the reconcile path within one run.
#
# WHY THIS SHAPE: it does NOT assert on workflow text. It EXTRACTS the actual
# bash of the "Open pull request" step from pricing-refresh.yml, substitutes the
# two GitHub expressions it uses (${{ steps.seed.outputs.branch_sha }} and
# ${{ github.token }}), stubs only `gh` (PR existence / create / comment / close),
# and RUNS that real bash against throwaway local git remotes. Assertions are on
# the resulting remote-branch git state (was it skipped? rebased onto current
# main? lease-rejected?). A guard aborts if extraction did not capture the two
# predicates the fix depends on, so a reformat that breaks extraction fails loud.
# The `gh` stub cannot run `gh -q`'s jq, so the same-repo fork filter is covered
# SEPARATELY by c9, which runs the workflow's actual jq expression through `jq`.
#
# Run:  bash Scripts/test-pricing-refresh-lifecycle.sh
# Exit: 0 = all cases pass; 1 = any failure (reasons printed).
#
# bash 3.2 compatible (stock macOS). No associative arrays.

WF="$(cd "$(dirname "$0")/.." && pwd)/.github/workflows/pricing-refresh.yml"
GEN="Sources/UsageCore/Resources/model-prices-generated.json"
GENDIR="Sources/UsageCore/Resources"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/pricing-lifecycle.XXXXXX")"
EXTRACTED="$ROOT/open-pr-step.sh"
PASS=0; FAIL=0

say() { printf '%s\n' "$*"; }
ok()   { PASS=$((PASS+1)); say "  PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); say "  FAIL: $1"; }

# ---- extract the real "Open pull request" run-block body -------------------
extract_step() {
  awk '
    /^      - name: Open pull request/      { instep=1 }
    instep && /^      - name: Reconcile stale evergreen PR/ { instep=0 }
    instep && started && /^      - name:/   { started=0 }
    instep && started                       { print }
    instep && /^        run: \|/            { started=1 }
  ' "$WF" | sed 's/^          //' \
    | sed 's/\${{ steps.seed.outputs.branch_sha }}/${BRANCH_SHA}/g' \
    | sed 's/\${{ github.token }}/dummy-token/g' > "$EXTRACTED"
  # Fidelity guard: the fix's two predicates must be present, or extraction/fix drifted.
  grep -q 'merge-base --is-ancestor HEAD "${BRANCH_SHA}"' "$EXTRACTED" \
    || { say "EXTRACTION GUARD FAILED: base-freshness predicate not found"; exit 2; }
  grep -q 'force-with-lease="\$BRANCH:${BRANCH_SHA}"' "$EXTRACTED" \
    || { say "EXTRACTION GUARD FAILED: explicit-lease predicate not found"; exit 2; }
  grep -q 'git merge-base --is-ancestor' "$EXTRACTED" || { say "guard: no merge-base"; exit 2; }
}

# ---- gh stub: PR existence via STUB_PR; record create/comment/close ---------
write_gh_stub() {
  mkdir -p "$ROOT/bin"
  cat > "$ROOT/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
if [ "$1" = "pr" ] && [ "$2" = "list" ]; then
  if [ -n "${STUB_PR:-}" ]; then echo "$STUB_PR"; fi
  exit 0
fi
# pr create / comment / close: succeed quietly (create echoes a URL)
if [ "$1" = "pr" ] && [ "$2" = "create" ]; then echo "https://example/pr/999"; fi
exit 0
STUB
  chmod +x "$ROOT/bin/gh"
}

# ---- git helpers ------------------------------------------------------------
gc() { git -C "$1" "${@:2}"; }   # git-in-dir

# Build a fresh origin (bare) + a seed clone; return via globals.
# $1 = main GEN content.  Sets ORIGIN, SEED, MAIN_BASE.
new_origin() {
  CASEDIR="$ROOT/$CASE"; rm -rf "$CASEDIR"; mkdir -p "$CASEDIR"
  ORIGIN="$CASEDIR/origin.git"; SEED="$CASEDIR/seed"
  git init -q --bare "$ORIGIN"
  # Seed as a normal repo with origin added (avoids the "cloned an empty repository"
  # warning that a clone of a still-empty bare would print on every case).
  git init -q "$SEED"; gc "$SEED" symbolic-ref HEAD refs/heads/main
  gc "$SEED" config user.email t@t.t; gc "$SEED" config user.name t
  mkdir -p "$SEED/$GENDIR"; printf '%s\n' "$1" > "$SEED/$GEN"
  gc "$SEED" add -A; gc "$SEED" commit -qm "main base"
  MAIN_BASE="$(gc "$SEED" rev-parse HEAD)"
  gc "$SEED" remote add origin "$ORIGIN"
  gc "$SEED" push -q origin HEAD:main
}
# Create evergreen branch off $1 (a main sha) with GEN content $2. Sets BRANCH_SHA.
new_branch() {
  gc "$SEED" checkout -q -b chore/pricing-auto "$1"
  printf '%s\n' "$2" > "$SEED/$GEN"; gc "$SEED" add -A; gc "$SEED" commit -qm "pricing change"
  BRANCH_SHA="$(gc "$SEED" rev-parse HEAD)"
  gc "$SEED" push -q origin HEAD:chore/pricing-auto
  gc "$SEED" checkout -q main
}
# Advance main by a docs-only commit (GEN unchanged). Sets MAIN_NOW.
advance_main_docs() {
  gc "$SEED" checkout -q main
  printf 'docs\n' > "$SEED/docs-$RANDOM.md"; gc "$SEED" add -A; gc "$SEED" commit -qm "docs (#168-like)"
  MAIN_NOW="$(gc "$SEED" rev-parse HEAD)"; gc "$SEED" push -q origin HEAD:main
}
# Make the runner work-clone at current origin/main, pre-fetch the branch (as the
# Seed step does), and set the regenerated working GEN to $1. Sets WORK.
make_work() {
  WORK="$CASEDIR/work"; rm -rf "$WORK"; git clone -q "$ORIGIN" "$WORK"
  gc "$WORK" config user.email t@t.t; gc "$WORK" config user.name t
  gc "$WORK" fetch -q origin
  gc "$WORK" reset -q --hard origin/main
  if gc "$WORK" ls-remote --exit-code -q origin refs/heads/chore/pricing-auto >/dev/null 2>&1; then
    gc "$WORK" fetch -q "origin" "+refs/heads/chore/pricing-auto:refs/remotes/origin/chore/pricing-auto"
  fi
  printf '%s\n' "$1" > "$WORK/$GEN"   # "regenerated" content
}
# Run the extracted step in WORK. Sets RC, OUT.
run_step() {
  GH_LOG="$CASEDIR/gh.log"; : > "$GH_LOG"
  # Invoke with -eo pipefail to mirror GitHub Actions' shell exactly
  # (`bash --noprofile --norc -eo pipefail {0}`). The extracted block ALSO
  # self-enables `set -euo pipefail` on its first line, so errexit is active from
  # the start either way (c7/c8/c10 go red precisely because it propagates) — this
  # just makes the harness's invocation identical to the real runner's.
  OUT="$( cd "$WORK" && PATH="$ROOT/bin:$PATH" GH_LOG="$GH_LOG" GH_TOKEN=x \
          STUB_PR="${STUB_PR:-}" BRANCH_SHA="${BRANCH_SHA:-}" bash -eo pipefail "$EXTRACTED" 2>&1 )"
  RC=$?
}
remote_branch_sha() { gc "$ORIGIN" rev-parse refs/heads/chore/pricing-auto 2>/dev/null; }
remote_branch_parent() { gc "$ORIGIN" rev-parse "refs/heads/chore/pricing-auto^" 2>/dev/null; }
remote_branch_gen() { gc "$ORIGIN" show "refs/heads/chore/pricing-auto:$GEN" 2>/dev/null; }

# ============================ BOOTSTRAP =====================================
extract_step
write_gh_stub

# ============================ CASES =========================================

# Case 1 — fresh base, identical content, PR open  => SKIP, no churn (regression).
CASE=c1; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'     # branch based on CURRENT main (no advance)
make_work '[EVERGREEN]'                    # regenerated == branch content
before="$(remote_branch_sha)"
run_step
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "nothing to push" \
   && [ "$(remote_branch_sha)" = "$before" ]; then
  ok "c1 fresh+identical+PR-open => skip, branch untouched, no churn"
else bad "c1 expected skip; RC=$RC branch moved? out=<$OUT>"; fi

# Case 2 — THE LIVELOCK: stale base, identical content, PR open => rebase onto main.
CASE=c2; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'     # branch based on OLD main
advance_main_docs                          # main -> MAIN_NOW (docs only; GEN unchanged)
make_work '[EVERGREEN]'                    # regenerated == branch content (upstream unchanged)
run_step
np="$(remote_branch_parent)"; ng="$(remote_branch_gen)"
if [ "$RC" -eq 0 ] && [ "$np" = "$MAIN_NOW" ] && [ "$ng" = '[EVERGREEN]' ] \
   && printf '%s' "$OUT" | grep -q "branch updated in place"; then
  ok "c2 stale base + identical content => branch rebased onto current main (parent==MAIN_NOW)"
else bad "c2 LIVELOCK not fixed; RC=$RC parent=$np want=$MAIN_NOW gen=$ng out=<$OUT>"; fi

# Case 3 — stale base, identical content, PR open, SECOND run => now skip (no loop).
CASE=c3; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
advance_main_docs
make_work '[EVERGREEN]'
run_step                                   # first run: rebases (as c2)
# second run observes the now-fresh branch:
BRANCH_SHA="$(remote_branch_sha)"
make_work '[EVERGREEN]'
run_step
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "nothing to push"; then
  ok "c3 after rebase, identical content + fresh base => skip (one-time rebase, not a loop)"
else bad "c3 expected skip on 2nd run; RC=$RC out=<$OUT>"; fi

# Case 4 — content differs, PR open => push update in place (existing behaviour).
CASE=c4; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'                  # regenerated differs from branch
run_step
if [ "$RC" -eq 0 ] && [ "$(remote_branch_gen)" = '[EVERGREEN-v2]' ] \
   && printf '%s' "$OUT" | grep -q "branch updated in place"; then
  ok "c4 content differs + PR open => branch updated in place"
else bad "c4 expected in-place update; RC=$RC gen=$(remote_branch_gen) out=<$OUT>"; fi

# Case 5 — identical content, fresh base, but NO PR open => push + create PR
#          (silent-green-deadlock avoidance: must not skip when no PR exists).
CASE=c5; STUB_PR=""
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
run_step
if [ "$RC" -eq 0 ] && grep -q "pr create" "$CASEDIR/gh.log"; then
  ok "c5 identical content but NO open PR => does not skip; creates PR"
else bad "c5 expected pr create; RC=$RC gh.log=$(cat "$CASEDIR/gh.log") out=<$OUT>"; fi

# Case 6 — branch absent (first evergreen) => plain push creates branch + PR.
CASE=c6; STUB_PR=""; BRANCH_SHA=""
new_origin '[MAIN]'
make_work '[EVERGREEN]'                      # no branch exists
run_step
if [ "$RC" -eq 0 ] && [ "$(remote_branch_gen)" = '[EVERGREEN]' ] \
   && grep -q "pr create" "$CASEDIR/gh.log"; then
  ok "c6 no branch => created branch + PR (plain push, no lease)"
else bad "c6 expected branch create; RC=$RC gen=$(remote_branch_gen) out=<$OUT>"; fi

# Case 7 — main moves DURING the run => abort red before push (TOCTOU, existing).
CASE=c7; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'                    # content differs so we'd otherwise push
beforesha="$(remote_branch_sha)"
advance_main_docs                              # origin/main moves AFTER work pinned HEAD
run_step
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -q "origin/main .*移動" \
   && [ "$(remote_branch_sha)" = "$beforesha" ]; then
  ok "c7 main moved mid-run => aborts red, branch untouched"
else bad "c7 expected abort; RC=$RC branch moved? out=<$OUT>"; fi

# Case 8 — branch moved since observation (lease mismatch) => push rejected red.
CASE=c8; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'          # BRANCH_SHA = observed tip
make_work '[EVERGREEN-v2]'                      # content differs => reaches push
# another writer force-updates the remote branch after observation:
gc "$SEED" checkout -q chore/pricing-auto
printf '%s\n' '[OTHER-WRITER]' > "$SEED/$GEN"; gc "$SEED" add -A; gc "$SEED" commit -qm "other"
gc "$SEED" push -q -f origin chore/pricing-auto; gc "$SEED" checkout -q main
other="$(remote_branch_sha)"
run_step
if [ "$RC" -ne 0 ] && [ "$(remote_branch_sha)" = "$other" ]; then
  ok "c8 branch moved since observation => explicit lease rejects push, no clobber"
else bad "c8 expected lease rejection; RC=$RC remote=$(remote_branch_sha) other=$other out=<$OUT>"; fi

# Case 9 — the same-repo fork filter is REAL (not a stubbed echo). The `gh` stub in
#   the other cases cannot run `gh -q`'s jq, so removing the filter would not be
#   caught there. Here we EXTRACT the actual jq expression from evergreen_pr() in
#   the workflow and run it through `jq` against same-repo + cross-repo fixtures:
#   it must keep the same-repo PR and drop a fork-only PR to empty. This FAILS if
#   `select(.isCrossRepository | not)` is ever removed or weakened.
CASE=c9
JQ_EXPR="$(grep -F 'select(.isCrossRepository | not)' "$WF" | grep -F -- "-q '" | head -1 | sed "s/.*-q '//; s/'.*//")"
if [ -z "$JQ_EXPR" ]; then
  bad "c9 could not extract evergreen_pr jq expression from workflow"
elif ! command -v jq >/dev/null 2>&1; then
  bad "c9 requires jq but it is not installed — fork-filter coverage is MANDATORY, not skippable"
else
  r_both="$(printf '%s' '[{"number":160,"isCrossRepository":false},{"number":77,"isCrossRepository":true}]' | jq -r "$JQ_EXPR")"
  r_fork="$(printf '%s' '[{"number":77,"isCrossRepository":true}]' | jq -r "$JQ_EXPR")"
  r_same="$(printf '%s' '[{"number":160,"isCrossRepository":false}]' | jq -r "$JQ_EXPR")"
  if [ "$r_both" = "160" ] && [ -z "$r_fork" ] && [ "$r_same" = "160" ]; then
    ok "c9 evergreen_pr jq filter keeps same-repo (160), drops fork-only (empty) [real filter expr]"
  else bad "c9 fork filter wrong: both=<$r_both> fork=<$r_fork> same=<$r_same> expr=<$JQ_EXPR>"; fi
fi

# Case 10 — fail-closed: a bad/absent branch_sha makes `merge-base --is-ancestor`
#   exit 128 (the error code the other cases never force). The gate must NOT
#   silently skip (that would be a livelock); it must fall through, and the
#   explicit lease then rejects the bogus expect — loud red, no clobber.
CASE=c10; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'                        # would otherwise be the c1 skip
BRANCH_SHA=1234567890123456789012345678901234567890   # valid-format but absent object
before="$(remote_branch_sha)"
run_step
if printf '%s' "$OUT" | grep -q "nothing to push"; then
  bad "c10 SILENTLY SKIPPED on bad branch_sha (merge-base=128 not fail-closed => livelock risk)"
elif [ "$RC" -ne 0 ] && [ "$(remote_branch_sha)" = "$before" ]; then
  ok "c10 bad branch_sha (merge-base=128) => does NOT skip; fails loud; branch not clobbered (fail-closed)"
else bad "c10 unexpected: RC=$RC branch moved? out=<$OUT>"; fi

# Case 11 — stale base AND content differs => rebuild on current main with the new
#   content (the combined path: both the is-ancestor and the diff conjuncts fail).
CASE=c11; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
advance_main_docs
make_work '[EVERGREEN-v3]'                     # base stale AND regenerated content changed
run_step
np="$(remote_branch_parent)"; ng="$(remote_branch_gen)"
if [ "$RC" -eq 0 ] && [ "$np" = "$MAIN_NOW" ] && [ "$ng" = '[EVERGREEN-v3]' ] \
   && printf '%s' "$OUT" | grep -q "branch updated in place"; then
  ok "c11 stale base + different content => rebased onto current main with new content"
else bad "c11: RC=$RC parent=$np want=$MAIN_NOW gen=$ng out=<$OUT>"; fi

say ""
say "lifecycle: $PASS passed, $FAIL failed"
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
