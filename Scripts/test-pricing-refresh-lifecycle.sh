#!/usr/bin/env bash
# Regression harness for the evergreen publish path in
# .github/workflows/pricing-refresh.yml: the stale-base livelock fix, the
# explicit-lease / create-only push, and the rule that an operational error from
# git or gh stops publication instead of being read as an answer.
#
# WHY THIS SHAPE: apart from the extraction guards and g1 it does NOT assert on workflow
# text. It EXTRACTS the actual bash of the Seed, Detect, "Open pull request" and
# Reconcile steps, substitutes only the GitHub expressions they contain, and RUNS
# that bash against throwaway local git remotes. Assertions are on the resulting
# remote refs and on the recorded gh/git calls. Two commands are wrapped:
#   gh  — a stub. It answers only the exact evergreen PR lookup (or fails it on
#         demand) and records every other call as a PR write. It cannot run `gh -q`'s
#         jq, so c9 runs the workflow's real jq expressions separately.
#   git — a pass-through to the real git that logs pushes and can force chosen
#         subcommands to exit with an operational error.
# Bash never sees how the steps are wired together: their order, the `id:` through which a
# later step reads a result, and the `if:` that decides whether it still runs after a
# failure. g1 evaluates the real `if:` expressions, and compares every line of the steps
# that no case runs with a copy, so an edit it does not know about is a failure too.
#
# NOT COVERED: GitHub itself (its receive-pack, the API, the runner); the workflow outside
# the job's steps (triggers, permissions, concurrency); the price generator and the
# validator (see test-pricing-dispositions.py).
#
# Run:  bash Scripts/test-pricing-refresh-lifecycle.sh
# Exit: 0 = every expected case passed; 1 = a failure or a missing case; 2 = the
#       steps could not be extracted from the workflow.
#
# bash 3.2 compatible (stock macOS). No associative arrays.

WF="$(cd "$(dirname "$0")/.." && pwd)/.github/workflows/pricing-refresh.yml"
GEN="Sources/UsageCore/Resources/model-prices-generated.json"
GENDIR="Sources/UsageCore/Resources"
EVERGREEN="chore/pricing-auto"
EXPECTED_PASS=35   # bump when adding a case; a case that silently stops running is a failure
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/pricing-lifecycle.XXXXXX")" || exit 2
trap 'rm -rf "$ROOT"' EXIT
REAL_GIT="$(command -v git)"
PASS=0; FAIL=0
# Hermetic git. An inherited GIT_DIR (set when run from a git hook) overrides `git -C` and
# would send the pushes below to that REAL repository's origin, so drop all such variables;
# also ignore the developer's own config (hooks path, signing, push.default…).
# shellcheck disable=SC2046  # one variable name per word is intended
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

say() { printf '%s\n' "$*"; }
ok()   { PASS=$((PASS+1)); say "  PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); say "  FAIL: $1"; }
# Failure detail shared by the f*/e* cases.
state() { printf 'RC=%s refs=<%s> pushes=<%s> gh=<%s> out=<%s>' \
            "$RC" "$(refs)" "$(cat "$PUSH_LOG")" "$(cat "$GH_LOG")" "$OUT"; }

# ---- extract the real run-block body of a named step ------------------------
extract_step() {  # $1 = exact step name, $2 = output file
  awk -v want="      - name: $1" '
    $0 == want                    { instep=1; next }
    instep && /^      - /         { instep=0; started=0 }
    instep && started             { print }
    instep && /^        run: [|]$/ { started=1 }
  ' "$WF" | sed 's/^          //' \
    | sed 's/\${{ steps.seed.outputs.branch_sha }}/${BRANCH_SHA}/g' \
    | sed 's/\${{ steps.validate.outcome }}/${VALIDATE_OUTCOME}/g' > "$2"
  # A reformat or a new expression must fail loudly, not run an empty or half-real body.
  [ -s "$2" ]             || { say "EXTRACTION GUARD FAILED: no run block for step '$1'"; exit 2; }
  ! grep -q '\${{' "$2"   || { say "EXTRACTION GUARD FAILED: unsubstituted expression in step '$1'"; exit 2; }
  bash -n "$2"            || { say "EXTRACTION GUARD FAILED: step '$1' does not parse"; exit 2; }
  printf '      - name: %s\n' "$1" >> "$ROOT/extracted"
}

# ---- gh stub: lookup via STUB_PR; anything but a lookup is logged as a write -
write_stubs() {
  mkdir -p "$ROOT/bin"
  cat > "$ROOT/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ printf 'gh'; printf ' %q' "$@"; printf '\n'; } >> "$GH_LOG"   # one line per call
if [ "$1" = "pr" ] && [ "$2" = "list" ]; then
  # Answer only the exact lookup (these four options plus -q): a query for another branch,
  # base or state, or one with an extra filter, must not be handed this PR.
  for want in "--head $EVERGREEN" "--base main" "--state open" "--json number,isCrossRepository"; do
    case " $* " in *" $want "*) ;; *) echo "gh stub: lookup without '$want'" >&2; exit 64 ;; esac
  done
  [ "$#" -eq 12 ] || { echo "gh stub: unexpected lookup arguments" >&2; exit 64; }
  n="$(grep -c '^gh pr list ' "$GH_LOG")"                       # this call's ordinal
  if [ "${STUB_LIST_FAIL_ON:-}" = "$n" ]; then
    printf '%s' "${STUB_LIST_FAIL_STDOUT:-}"
    echo "HTTP 502: Bad Gateway (https://api.github.com/graphql)" >&2
    exit "$STUB_LIST_RC"
  fi
  if [ -n "${STUB_PR:-}" ]; then echo "$STUB_PR"; fi
  exit 0
fi
# pr create / comment / close: succeed quietly (create echoes a URL)
if [ "$1" = "pr" ] && [ "$2" = "create" ]; then echo "https://example/pr/999"; fi
exit 0
STUB
  cat > "$ROOT/bin/git" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "push" ]; then echo "git $*" >> "$PUSH_LOG"; fi
# shellcheck disable=SC2254  # GIT_FAULT is a glob over "<subcommand> <first argument>"
case "$1 ${2:-}" in ${GIT_FAULT:-no-fault})
  echo "git $*" >> "$FAULT_LOG"
  echo "fatal: injected operational error" >&2
  exit "$GIT_FAULT_RC" ;;
esac
exec "$REAL_GIT" "$@"
STUB
  chmod +x "$ROOT/bin/gh" "$ROOT/bin/git"
}

# ---- case setup -------------------------------------------------------------
gc() { git -C "$1" "${@:2}"; }   # git-in-dir (the harness's own git; never the wrapper)

# Start a case. Resets every knob so nothing leaks in from the previous case.
begin() {
  CASE="$1"; CASEDIR="$ROOT/$CASE"; mkdir -p "$CASEDIR"
  STUB_PR=""; STUB_LIST_FAIL_ON=""; STUB_LIST_FAIL_STDOUT=""; STUB_LIST_RC=4
  GIT_FAULT=""; GIT_FAULT_RC=128
  BRANCH_SHA=""; VALIDATE_OUTCOME=""; CHANGED=""
  GH_LOG="$CASEDIR/gh.log"; PUSH_LOG="$CASEDIR/push.log"; FAULT_LOG="$CASEDIR/fault.log"
  : > "$GH_LOG"; : > "$PUSH_LOG"; : > "$FAULT_LOG"
}
# Build a fresh origin (bare) + a seed clone; return via globals.
# $1 = main GEN content.  Sets ORIGIN, SEED, MAIN_BASE, MAIN_NOW.
new_origin() {
  ORIGIN="$CASEDIR/origin.git"; SEED="$CASEDIR/seed"
  git init -q --bare "$ORIGIN"; gc "$ORIGIN" symbolic-ref HEAD refs/heads/main
  # Seed as a normal repo with origin added (avoids the "cloned an empty repository"
  # warning that a clone of a still-empty bare would print on every case).
  git init -q "$SEED"; gc "$SEED" symbolic-ref HEAD refs/heads/main
  gc "$SEED" config user.email t@t.t; gc "$SEED" config user.name t
  mkdir -p "$SEED/$GENDIR"; printf '%s\n' "$1" > "$SEED/$GEN"
  gc "$SEED" add -A; gc "$SEED" commit -qm "main base"
  MAIN_BASE="$(gc "$SEED" rev-parse HEAD)"; MAIN_NOW="$MAIN_BASE"
  gc "$SEED" remote add origin "$ORIGIN"
  gc "$SEED" push -q origin HEAD:main
}
# Create evergreen branch off $1 (a main sha) with GEN content $2. Sets BRANCH_SHA.
new_branch() {
  gc "$SEED" checkout -q -b "$EVERGREEN" "$1"
  printf '%s\n' "$2" > "$SEED/$GEN"; gc "$SEED" add -A; gc "$SEED" commit -qm "pricing change"
  BRANCH_SHA="$(gc "$SEED" rev-parse HEAD)"
  gc "$SEED" push -q origin "HEAD:$EVERGREEN"
  gc "$SEED" checkout -q main
}
# Advance main by a docs-only commit (GEN unchanged). Sets MAIN_NOW.
advance_main_docs() {
  gc "$SEED" checkout -q main
  printf 'docs\n' > "$SEED/docs.md"; gc "$SEED" add -A; gc "$SEED" commit -qm "docs (#168-like)"
  MAIN_NOW="$(gc "$SEED" rev-parse HEAD)"; gc "$SEED" push -q origin HEAD:main
}
# The runner's checkout at current origin/main, before any step ran. Sets WORK.
make_clone() {
  WORK="$CASEDIR/work"; rm -rf "$WORK"; git clone -q "$ORIGIN" "$WORK"
  gc "$WORK" config user.email t@t.t; gc "$WORK" config user.name t
  gc "$WORK" reset -q --hard origin/main
  gc "$WORK" fetch -q origin main   # like actions/checkout: an earlier fetch has left a FETCH_HEAD behind
}
regenerate() { printf '%s\n' "$1" > "$WORK/$GEN"; }   # stands in for update-price-list.py
# Shortcut for cases that set BRANCH_SHA themselves instead of running the Seed step:
# clone, pre-fetch the branch (as Seed does), and set the regenerated content to $1.
make_work() {
  make_clone
  if gc "$WORK" ls-remote --exit-code -q origin "refs/heads/$EVERGREEN" >/dev/null 2>&1; then
    gc "$WORK" fetch -q origin "+refs/heads/$EVERGREEN:refs/remotes/origin/$EVERGREEN"
  fi
  regenerate "$1"
}

# ---- run extracted step bodies ----------------------------------------------
# pricing-refresh.yml sets no `shell:`, so the runner invokes `bash -e {0}` (no
# pipefail). Mirror exactly that: a step that needs more must enable it itself.
run_body() {  # $1 = extracted body. Sets RC, OUT.
  OUT="$( cd "$WORK" && PATH="$ROOT/bin:$PATH" REAL_GIT="$REAL_GIT" GH_TOKEN=x EVERGREEN="$EVERGREEN" \
          GH_LOG="$GH_LOG" PUSH_LOG="$PUSH_LOG" FAULT_LOG="$FAULT_LOG" \
          STUB_PR="$STUB_PR" STUB_LIST_FAIL_ON="$STUB_LIST_FAIL_ON" \
          STUB_LIST_FAIL_STDOUT="$STUB_LIST_FAIL_STDOUT" STUB_LIST_RC="$STUB_LIST_RC" \
          GIT_FAULT="$GIT_FAULT" GIT_FAULT_RC="$GIT_FAULT_RC" \
          BRANCH_SHA="$BRANCH_SHA" VALIDATE_OUTCOME="$VALIDATE_OUTCOME" \
          RUNNER_TEMP="$CASEDIR" GITHUB_ENV="$CASEDIR/env" GITHUB_OUTPUT="$CASEDIR/output" \
          bash -e "$1" 2>&1 )"
  RC=$?
}
run_step() { run_body "$ROOT/open-pr.sh"; }
run_seed() {    # real Seed step. Sets BRANCH_SHA from the step's own output.
  : > "$CASEDIR/output"; run_body "$ROOT/seed.sh"
  BRANCH_SHA="$(sed -n 's/^branch_sha=//p' "$CASEDIR/output")"
}
run_detect() {  # real Detect step. Sets CHANGED ("" = the step wrote no answer).
  : > "$CASEDIR/output"; run_body "$ROOT/detect.sh"
  CHANGED="$(sed -n 's/^changed=//p' "$CASEDIR/output")"
}

# ---- observations -----------------------------------------------------------
remote_branch_sha() { gc "$ORIGIN" rev-parse -q --verify "refs/heads/$EVERGREEN" 2>/dev/null; }
remote_branch_parent() { gc "$ORIGIN" rev-parse -q --verify "refs/heads/$EVERGREEN^" 2>/dev/null; }
remote_branch_gen() { gc "$ORIGIN" show "refs/heads/$EVERGREEN:$GEN" 2>/dev/null; }
refs() { gc "$ORIGIN" for-each-ref --format='%(refname)=%(objectname)'; }   # every remote ref
# A publish touched nothing but the evergreen branch: main unmoved, no other ref created.
only_evergreen_written() { [ "$(refs | grep -v "^refs/heads/$EVERGREEN=")" = "refs/heads/main=$MAIN_NOW" ]; }
pushes() { grep -c . "$PUSH_LOG"; }
pr_writes() { grep -v '^gh pr list ' "$GH_LOG"; }   # fail-closed: any non-lookup gh call is a write
only_pr_create() { [ "$(pr_writes | grep -c .)" -eq 1 ] && pr_writes | grep -q "^gh pr create --base main --head $EVERGREEN "; }
# The step stopped on an operational error BEFORE publishing: exit code $1 propagated,
# an ::error:: line naming $2, every remote ref identical to $3, no push even
# attempted, no PR write.
stopped_before_publish() {
  [ "$RC" -eq "$1" ] && printf '%s\n' "$OUT" | grep '^::error::' | grep -qF -- "$2" \
    && [ "$(refs)" = "$3" ] && [ "$(pushes)" -eq 0 ] && [ -z "$(pr_writes)" ]
}

# ---- step conditions --------------------------------------------------------
# Would GitHub run this step? Evaluates its real `if:` with jq. $1 = step name, $2 = have all
# earlier steps succeeded (true|false), $3 = steps.diff.outputs.changed, $4 =
# steps.validate.outcome. Prints 1, 0, or ? (a missing step, or an expression this does not
# understand: a failure, never a guess).
# Understood: success(), failure(), always(), and those two values compared with a quoted
# string, joined by && || ( ). There jq agrees with GitHub once case is folded (GitHub ignores
# case; the values passed in are lower case already). It does not beyond that: GitHub coerces
# types, so an empty output == 0, == null and == false.
step_runs() {
  local e rest
  grep -qxF "      - name: $1" "$WF" || { printf '?'; return; }
  e="$(awk -v want="      - name: $1" '
    $0 == want { s=1; next } s && /^      - / { exit } s && sub(/^        if: /, "") { print tolower($0); exit }' "$WF")"
  rest="$(printf '%s' "$e" | sed -E "s/steps\.(diff\.outputs\.changed|validate\.outcome) *[!=]= *'[a-z]*'//g
    s/(success|failure|always)\(\)//g; s/&&//g; s/\|\|//g; s/[() ]//g")"
  [ -z "$rest" ] || { printf '?'; return; }
  # GitHub applies a default success() unless the condition itself has a status function.
  case "$e" in
    "") e='success()' ;;
    *"success()"*|*"failure()"*|*"always()"*) ;;
    *) e="success() && ($e)" ;;
  esac
  e="$(printf '%s' "$e" | sed "s/'/\"/g; s/&&/and/g; s/||/or/g
    s/success()/\$ok/g; s/failure()/(\$ok|not)/g; s/always()/true/g
    s/steps\.diff\.outputs\.changed/\$changed/g; s/steps\.validate\.outcome/\$validate/g")"
  case "$(jq -n --argjson ok "$2" --arg changed "$3" --arg validate "$4" "$e" 2>/dev/null)" in
    true) printf 1 ;; false) printf 0 ;; *) printf '?' ;;
  esac
}

# ============================ BOOTSTRAP =====================================
# run_body and step_runs assume the runner's defaults for a failing command: `bash -e`, and
# a failed step fails the job. An override would make both of them test something else.
if grep -nE '^ *(- )?(shell|defaults|continue-on-error):' "$WF"; then
  say "EXTRACTION GUARD FAILED: the workflow overrides default failure handling (above)"; exit 2
fi
extract_step "Seed generated state from open evergreen branch" "$ROOT/seed.sh"
extract_step "Detect changes"                                  "$ROOT/detect.sh"
extract_step "Open pull request"                               "$ROOT/open-pr.sh"
extract_step "Reconcile stale evergreen PR"                    "$ROOT/reconcile.sh"
write_stubs
# Extraction fidelity: the captured body must contain the two predicates the fix relies
# on. Reported as a failure (not an abort) so the behavioural cases below still run.
grep -q 'git merge-base --is-ancestor HEAD ' "$ROOT/open-pr.sh" || bad "guard: base-freshness predicate not extracted"
grep -q -- 'git push --force-with-lease="\$BRANCH:' "$ROOT/open-pr.sh" || bad "guard: explicit-lease push not extracted"

# ============================ CASES =========================================
say "-- decision matrix"

# Case 1 — fresh base, identical content, PR open  => SKIP, no churn (regression).
begin c1; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'     # branch based on CURRENT main (no advance)
make_work '[EVERGREEN]'                    # regenerated == branch content
before="$(refs)"
run_step
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "nothing to push" \
   && [ "$(refs)" = "$before" ] && [ "$(pushes)" -eq 0 ] && [ -z "$(pr_writes)" ]; then
  ok "c1 fresh+identical+PR-open => skip, branch untouched, no churn"
else bad "c1 expected skip; $(state)"; fi

# Case 2 — THE LIVELOCK: stale base, identical content, PR open => rebase onto main.
begin c2; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'     # branch based on OLD main
advance_main_docs                          # main -> MAIN_NOW (docs only; GEN unchanged)
make_work '[EVERGREEN]'                    # regenerated == branch content (upstream unchanged)
run_step
np="$(remote_branch_parent)"; ng="$(remote_branch_gen)"
if [ "$RC" -eq 0 ] && [ "$np" = "$MAIN_NOW" ] && [ "$ng" = '[EVERGREEN]' ] && only_evergreen_written \
   && printf '%s' "$OUT" | grep -q "branch updated in place" && [ -z "$(pr_writes)" ]; then
  ok "c2 stale base + identical content => branch rebased onto current main (parent==MAIN_NOW)"
else bad "c2 LIVELOCK not fixed; want parent=$MAIN_NOW; $(state)"; fi

# Case 3 — stale base, identical content, PR open, SECOND run => now skip (no loop).
begin c3; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
advance_main_docs
make_work '[EVERGREEN]'
run_step                                   # first run: rebases (as c2)
# second run observes the now-fresh branch:
BRANCH_SHA="$(remote_branch_sha)"
make_work '[EVERGREEN]'
run_step
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q "nothing to push" \
   && [ "$(pushes)" -eq 1 ] && [ "$(remote_branch_sha)" = "$BRANCH_SHA" ] \
   && only_evergreen_written && [ -z "$(pr_writes)" ]; then
  ok "c3 after rebase, identical content + fresh base => skip (one-time rebase, not a loop)"
else bad "c3 expected skip on 2nd run; $(state)"; fi

# Case 4 — content differs, PR open => push update in place (existing behaviour).
begin c4; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'                  # regenerated differs from branch
run_step
if [ "$RC" -eq 0 ] && [ "$(remote_branch_gen)" = '[EVERGREEN-v2]' ] && only_evergreen_written \
   && printf '%s' "$OUT" | grep -q "branch updated in place" && [ -z "$(pr_writes)" ]; then
  ok "c4 content differs + PR open => branch updated in place"
else bad "c4 expected in-place update; $(state)"; fi

# Case 5 — identical content, fresh base, but NO PR open => push + create PR
#          (silent-green-deadlock avoidance: must not skip when no PR exists).
begin c5; STUB_PR=""
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
run_step
if [ "$RC" -eq 0 ] && only_pr_create && only_evergreen_written; then
  ok "c5 identical content but NO open PR => does not skip; creates PR"
else bad "c5 expected pr create; $(state)"; fi

# Case 6 — branch absent (first evergreen) => create-only push creates branch + PR.
begin c6; STUB_PR=""; BRANCH_SHA=""
new_origin '[MAIN]'
make_work '[EVERGREEN]'                      # no branch exists
run_step
if [ "$RC" -eq 0 ] && [ "$(remote_branch_gen)" = '[EVERGREEN]' ] \
   && [ "$(remote_branch_parent)" = "$MAIN_BASE" ] && only_pr_create && only_evergreen_written; then
  ok "c6 no branch => created branch on current main + PR"
else bad "c6 expected branch create; $(state)"; fi

# Case 7 — main moves DURING the run => abort red before push (TOCTOU, existing).
begin c7; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'                    # content differs so we'd otherwise push
advance_main_docs                              # origin/main moves AFTER work pinned HEAD
before="$(refs)"
run_step
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -q "origin/main .*移動" \
   && [ "$(refs)" = "$before" ] && [ "$(pushes)" -eq 0 ] && [ -z "$(pr_writes)" ]; then
  ok "c7 main moved mid-run => aborts red, branch untouched"
else bad "c7 expected abort; $(state)"; fi

# Case 8 — branch moved since observation (lease mismatch) => push rejected red.
begin c8; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'          # BRANCH_SHA = observed tip
make_work '[EVERGREEN-v2]'                      # content differs => reaches push
# another writer force-updates the remote branch after observation:
gc "$SEED" checkout -q "$EVERGREEN"
printf '%s\n' '[OTHER-WRITER]' > "$SEED/$GEN"; gc "$SEED" add -A; gc "$SEED" commit -qm "other"
gc "$SEED" push -q -f origin "$EVERGREEN"; gc "$SEED" checkout -q main
before="$(refs)"
run_step
if [ "$RC" -ne 0 ] && [ "$(pushes)" -eq 1 ] && [ "$(refs)" = "$before" ] && [ -z "$(pr_writes)" ]; then
  ok "c8 branch moved since observation => explicit lease rejects push, no clobber"
else bad "c8 expected lease rejection; $(state)"; fi

# Case 9 — the same-repo fork filter is REAL (not a stubbed echo). The `gh` stub in
#   the other cases cannot run `gh -q`'s jq, so removing the filter would not be
#   caught there. Here we take the actual jq expression out of EACH step that looks up
#   the evergreen PR (publish and reconcile, checked separately so that one cannot stand
#   in for the other) and run it through `jq` against same-repo + cross-repo fixtures:
#   it must keep the same-repo PR and drop a fork-only PR to empty. This FAILS if
#   `select(.isCrossRepository | not)` is ever removed or weakened in either place.
begin c9
if ! command -v jq >/dev/null 2>&1; then
  bad "c9 requires jq but it is not installed — fork-filter coverage is MANDATORY, not skippable"
else
  wrong=""
  for step in open-pr reconcile; do
    JQ_EXPR="$(grep -F -- "-q '" "$ROOT/$step.sh" | sed "s/.*-q '//; s/'.*//")"   # two lookups => invalid jq => fails
    r_both="$(printf '%s' '[{"number":77,"isCrossRepository":true},{"number":160,"isCrossRepository":false}]' | jq -r "$JQ_EXPR" 2>&1)"
    r_fork="$(printf '%s' '[{"number":77,"isCrossRepository":true}]' | jq -r "$JQ_EXPR" 2>&1)"
    r_same="$(printf '%s' '[{"number":160,"isCrossRepository":false}]' | jq -r "$JQ_EXPR" 2>&1)"
    r_none="$(printf '%s' '[]' | jq -r "$JQ_EXPR" 2>&1)"
    if [ -z "$JQ_EXPR" ] || [ "$r_both" != "160" ] || [ -n "$r_fork" ] || [ "$r_same" != "160" ] || [ -n "$r_none" ]; then
      wrong="$wrong [$step: both=<$r_both> fork=<$r_fork> same=<$r_same> none=<$r_none> expr=<$JQ_EXPR>]"
    fi
  done
  if [ -z "$wrong" ]; then
    ok "c9 both lookups' jq filters keep the same-repo PR (160), drop a fork-only PR to empty [real filter exprs]"
  else bad "c9 fork filter wrong:$wrong"; fi
fi

# Case 10 — a GENUINE merge-base error (no injection): branch_sha is well-formed but its
#   object is absent, so git itself exits 128. Must not silently skip (livelock) and must
#   not reach the push at all — the operational error is what stops it, not the lease.
begin c10; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'                        # would otherwise be the c1 skip
BRANCH_SHA=1234567890123456789012345678901234567890   # valid-format but absent object
before="$(refs)"
run_step
if printf '%s' "$OUT" | grep -q "nothing to push"; then
  bad "c10 SILENTLY SKIPPED on bad branch_sha (merge-base=128 not fail-closed => livelock risk)"
elif stopped_before_publish 128 "git merge-base --is-ancestor" "$before"; then
  ok "c10 bad branch_sha (merge-base=128) => does NOT skip; stops before push; branch not clobbered"
else bad "c10 unexpected; $(state)"; fi

# Case 11 — stale base AND content differs => rebuild on current main with the new
#   content (the combined path: neither "fresh" nor "same" holds).
begin c11; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
advance_main_docs
make_work '[EVERGREEN-v3]'                     # base stale AND regenerated content changed
run_step
np="$(remote_branch_parent)"; ng="$(remote_branch_gen)"
if [ "$RC" -eq 0 ] && [ "$np" = "$MAIN_NOW" ] && [ "$ng" = '[EVERGREEN-v3]' ] && only_evergreen_written \
   && printf '%s' "$OUT" | grep -q "branch updated in place" && [ -z "$(pr_writes)" ]; then
  ok "c11 stale base + different content => rebased onto current main with new content"
else bad "c11 want parent=$MAIN_NOW; $(state)"; fi

# ---------------------------------------------------------------------------
say "-- F1: branch absent at Seed => create-only"

# f1a — the discriminating race: the branch appears AT CURRENT MAIN after the real Seed
#   step saw none. Our commit is a fast-forward of it, so a plain push would advance it.
begin f1a
new_origin '[MAIN]'; make_clone
run_seed; seen="$RC:$BRANCH_SHA"
regenerate '[EVERGREEN]'
gc "$SEED" push -q origin "$MAIN_BASE:refs/heads/$EVERGREEN"
before="$(refs)"
run_step
if [ "$seen" = "0:" ] && [ "$RC" -ne 0 ] && [ "$(pushes)" -eq 1 ] \
   && [ "$(refs)" = "$before" ] && [ -z "$(pr_writes)" ]; then
  ok "f1a concurrently created at main tip (fast-forwardable) => push rejected, ref identical"
else bad "f1a concurrently created branch was updated? seed=<$seen>; $(state)"; fi

# f1b — same race, but the other writer's branch has its own commit.
begin f1b
new_origin '[MAIN]'; make_clone
run_seed; seen="$RC:$BRANCH_SHA"
regenerate '[EVERGREEN]'
new_branch "$MAIN_BASE" '[OTHER-WRITER]'; BRANCH_SHA=""   # created after Seed observed absence
before="$(refs)"
run_step
if [ "$seen" = "0:" ] && [ "$RC" -ne 0 ] && [ "$(pushes)" -eq 1 ] \
   && [ "$(refs)" = "$before" ] && [ -z "$(pr_writes)" ]; then
  ok "f1b concurrently created with other content => push rejected, ref identical"
else bad "f1b concurrently created branch was updated? seed=<$seen>; $(state)"; fi

# f1c — the narrowest window: created after our push read the remote's refs but before the
#   update is sent (git runs pre-push exactly there). The server-side create must lose.
begin f1c
new_origin '[MAIN]'; make_clone
run_seed; seen="$RC:$BRANCH_SHA"
regenerate '[EVERGREEN]'
mkdir -p "$WORK/.git/hooks"
printf '#!/bin/sh\n"%s" --git-dir="%s" update-ref "refs/heads/%s" %s\n' \
  "$REAL_GIT" "$ORIGIN" "$EVERGREEN" "$MAIN_BASE" > "$WORK/.git/hooks/pre-push"
chmod +x "$WORK/.git/hooks/pre-push"
run_step
if [ "$seen" = "0:" ] && [ "$RC" -ne 0 ] && [ "$(pushes)" -eq 1 ] \
   && [ "$(remote_branch_sha)" = "$MAIN_BASE" ] && [ -z "$(pr_writes)" ]; then
  ok "f1c created between ref advertisement and update => server rejects, ref identical"
else bad "f1c concurrently created branch was updated? seed=<$seen>; $(state)"; fi

# f1d — the mirror image: present at Seed, deleted before the push => not resurrected.
begin f1d; STUB_PR=""
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'
gc "$SEED" push -q origin ":refs/heads/$EVERGREEN"
before="$(refs)"
run_step
if [ "$RC" -ne 0 ] && [ "$(pushes)" -eq 1 ] && [ "$(refs)" = "$before" ] \
   && [ -z "$(remote_branch_sha)" ] && [ -z "$(pr_writes)" ]; then
  ok "f1d branch deleted since observation => push rejected, not resurrected"
else bad "f1d deleted branch was resurrected? $(state)"; fi

# f1e — create-only rests on Seed having really observed absence, so a FAILED ls-remote
#   must not be reported as an absent branch.
begin f1e; GIT_FAULT="ls-remote --exit-code"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_clone
before="$(refs)"
run_seed
if stopped_before_publish 128 "git ls-remote" "$before" && ! grep -q '^branch_sha=' "$CASEDIR/output"; then
  ok "f1e seed: ls-remote error => red, not reported as 'branch absent'"
else bad "f1e output=<$(cat "$CASEDIR/output")>; $(state)"; fi

# f1f — nor may a branch that IS there come out as absent because a later git command in the
#   Seed step failed: an empty branch_sha would turn the lease into create-only.
missed=""
for fault in "fetch -q" "restore --worktree" "rev-parse FETCH_HEAD"; do
  begin "f1f-${fault%% *}"; GIT_FAULT="$fault"
  new_origin '[MAIN]'
  new_branch "$MAIN_BASE" '[EVERGREEN]'
  make_clone
  before="$(refs)"
  run_seed
  if [ "$RC" -ne 128 ] || [ "$(grep -c . "$FAULT_LOG")" -ne 1 ] || [ "$(refs)" != "$before" ] \
     || grep -q '^branch_sha=' "$CASEDIR/output"; then
    missed="$missed [git $fault: output=<$(cat "$CASEDIR/output")> $(state)]"
  fi
done
if [ -z "$missed" ]; then
  ok "f1f seed: branch present but fetch/restore/rev-parse fails => red, not 'branch absent'"
else bad "f1f$missed"; fi

# ---------------------------------------------------------------------------
say "-- F2: a failed PR lookup is not 'no PR'"
# (The successful-but-empty lookup is c5/c6: it creates exactly one PR.)

# f2a — state that would be a clean skip; the lookup fails.
begin f2a; STUB_PR=160; STUB_LIST_FAIL_ON=1
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
before="$(refs)"
run_step
if stopped_before_publish 4 "gh pr list" "$before"; then
  ok "f2a lookup fails (identical content, PR really open) => stops; no push, no PR write"
else bad "f2a; $(state)"; fi

# f2b — content differs, so the push does not depend on the lookup; still stop first.
begin f2b; STUB_PR=160; STUB_LIST_FAIL_ON=1
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'
before="$(refs)"
run_step
if stopped_before_publish 4 "gh pr list" "$before"; then
  ok "f2b lookup fails (content differs) => stops before the push"
else bad "f2b; $(state)"; fi

# f2c — no branch yet: a failed lookup must not create one.
begin f2c; STUB_LIST_FAIL_ON=1
new_origin '[MAIN]'
make_work '[EVERGREEN]'
before="$(refs)"
run_step
if stopped_before_publish 4 "gh pr list" "$before" && [ -z "$(remote_branch_sha)" ]; then
  ok "f2c lookup fails (no branch) => no branch created, no PR write"
else bad "f2c; $(state)"; fi

# f2d — gh printed a number and THEN failed: partial output is not an answer, so this must
#   not turn into a green skip.
begin f2d; STUB_PR=160; STUB_LIST_FAIL_ON=1; STUB_LIST_FAIL_STDOUT=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
before="$(refs)"
run_step
if stopped_before_publish 4 "gh pr list" "$before"; then
  ok "f2d lookup fails after partial output => stops red, not a green skip"
else bad "f2d; $(state)"; fi

# f2e — first lookup succeeds (no PR), branch is published, SECOND lookup fails: must not
#   fall into `gh pr create`. The next run, with a working lookup, opens the one PR.
begin f2e; STUB_PR=""; STUB_LIST_FAIL_ON=2
new_origin '[MAIN]'
make_work '[EVERGREEN]'
run_step
first=no
if [ "$RC" -eq 4 ] && printf '%s\n' "$OUT" | grep '^::error::' | grep -qF "gh pr list" \
   && [ "$(pushes)" -eq 1 ] && [ "$(remote_branch_gen)" = '[EVERGREEN]' ] \
   && [ "$(remote_branch_parent)" = "$MAIN_BASE" ] && only_evergreen_written && [ -z "$(pr_writes)" ]; then
  first=yes
fi
detail="$(state)"
STUB_LIST_FAIL_ON=""; BRANCH_SHA="$(remote_branch_sha)"
make_work '[EVERGREEN]'
run_step
if [ "$first" = yes ] && [ "$RC" -eq 0 ] && only_pr_create && only_evergreen_written; then
  ok "f2e lookup fails after the push => stops red, no gh pr create; next run opens the PR"
else bad "f2e first run: $detail; next run: $(state)"; fi

# f2f/g/h — the Reconcile step does the same lookup before it comments and closes.
begin f2f; WORK="$CASEDIR"; STUB_PR=160; STUB_LIST_FAIL_ON=1; VALIDATE_OUTCOME=failure
run_body "$ROOT/reconcile.sh"
if [ "$RC" -eq 4 ] && [ -z "$(pr_writes)" ]; then
  ok "f2f reconcile: lookup fails => red, nothing commented or closed"
else bad "f2f RC=$RC gh=<$(cat "$GH_LOG")> out=<$OUT>"; fi
begin f2g; WORK="$CASEDIR"; STUB_PR=""; VALIDATE_OUTCOME=failure
run_body "$ROOT/reconcile.sh"
if [ "$RC" -eq 0 ] && [ -z "$(pr_writes)" ]; then
  ok "f2g reconcile: lookup succeeds, no PR => green no-op"
else bad "f2g RC=$RC gh=<$(cat "$GH_LOG")> out=<$OUT>"; fi
begin f2h; WORK="$CASEDIR"; STUB_PR=160; VALIDATE_OUTCOME=skipped
run_body "$ROOT/reconcile.sh"
if [ "$RC" -eq 0 ] && [ "$(pr_writes | cut -d' ' -f1-4)" = "gh pr comment 160
gh pr close 160" ]; then
  ok "f2h reconcile: lookup finds the PR => comments on and closes exactly that PR"
else bad "f2h RC=$RC gh=<$(cat "$GH_LOG")> out=<$OUT>"; fi

# f2i — not just exit 4: any failure of gh is a failed lookup, at each of the three lookups.
missed=""
for code in 1 2 127 255; do
  begin "f2i-first-$code"; STUB_PR=160; STUB_LIST_FAIL_ON=1; STUB_LIST_RC="$code"
  new_origin '[MAIN]'
  new_branch "$MAIN_BASE" '[EVERGREEN]'
  make_work '[EVERGREEN-v2]'
  before="$(refs)"
  run_step
  stopped_before_publish "$code" "gh pr list" "$before" || missed="$missed [before push, exit $code: $(state)]"

  begin "f2i-second-$code"; STUB_LIST_FAIL_ON=2; STUB_LIST_RC="$code"
  new_origin '[MAIN]'
  make_work '[EVERGREEN]'
  run_step
  { [ "$RC" -eq "$code" ] && [ "$(pushes)" -eq 1 ] && only_evergreen_written && [ -z "$(pr_writes)" ]; } \
    || missed="$missed [after push, exit $code: $(state)]"

  begin "f2i-reconcile-$code"; WORK="$CASEDIR"; STUB_PR=160; STUB_LIST_FAIL_ON=1; STUB_LIST_RC="$code"; VALIDATE_OUTCOME=failure
  run_body "$ROOT/reconcile.sh"
  { [ "$RC" -eq "$code" ] && [ -z "$(pr_writes)" ]; } \
    || missed="$missed [reconcile, exit $code: RC=$RC gh=<$(cat "$GH_LOG")>]"
done
if [ -z "$missed" ]; then ok "f2i lookup exit 1/2/127/255 => red, exit code propagated, no PR write"
else bad "f2i$missed"; fi

# ---------------------------------------------------------------------------
say "-- F3: exit 0 / exit 1 are answers, anything else stops publication"
# (Exit 0 and exit 1 of both commands are c1, c2, c4 and c11.)

# f3a — merge-base fails operationally although the seed SHA is valid and present. The
#   lease would accept a push here, so only the exit-code check can stop publication.
begin f3a; STUB_PR=160; GIT_FAULT="merge-base --is-ancestor"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
before="$(refs)"
run_step
if gc "$WORK" cat-file -e "$BRANCH_SHA^{commit}" && [ "$BRANCH_SHA" = "$(remote_branch_sha)" ] \
   && [ "$(grep -c . "$FAULT_LOG")" -eq 1 ] \
   && stopped_before_publish 128 "git merge-base --is-ancestor" "$before"; then
  ok "f3a valid seed SHA + merge-base error (identical content) => stops; ref identical"
else bad "f3a fault=<$(cat "$FAULT_LOG")>; $(state)"; fi

# f3b — same fault when there is a genuine change to publish.
begin f3b; STUB_PR=160; GIT_FAULT="merge-base --is-ancestor"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'
before="$(refs)"
run_step
if gc "$WORK" cat-file -e "$BRANCH_SHA^{commit}" && [ "$(grep -c . "$FAULT_LOG")" -eq 1 ] \
   && stopped_before_publish 128 "git merge-base --is-ancestor" "$before"; then
  ok "f3b valid seed SHA + merge-base error (content differs) => stops; ref identical"
else bad "f3b fault=<$(cat "$FAULT_LOG")>; $(state)"; fi

# f3c — git diff --quiet fails operationally in the publish step.
begin f3c; STUB_PR=160; GIT_FAULT="diff --quiet"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN]'
before="$(refs)"
run_step
if [ "$(grep -c . "$FAULT_LOG")" -eq 1 ] && stopped_before_publish 128 "git diff --quiet" "$before"; then
  ok "f3c valid seed SHA + git diff error => stops; ref identical"
else bad "f3c fault=<$(cat "$FAULT_LOG")>; $(state)"; fi

# f3d — not just 128: every exit code other than 0/1 is an operational error.
missed=""
for fault in "merge-base --is-ancestor" "diff --quiet"; do
  for code in 2 129 137 255; do
    begin "f3d-${fault%% *}-$code"; STUB_PR=160; GIT_FAULT="$fault"; GIT_FAULT_RC="$code"
    new_origin '[MAIN]'
    new_branch "$MAIN_BASE" '[EVERGREEN]'
    make_work '[EVERGREEN]'
    before="$(refs)"
    run_step
    stopped_before_publish "$code" "git $fault" "$before" || missed="$missed [git $fault=$code: $(state)]"
  done
done
if [ -z "$missed" ]; then ok "f3d exit 2/129/137/255 from either command => stops, exit code propagated"
else bad "f3d$missed"; fi

# f3e — the Detect step runs git diff --quiet too. An error there must yield NO answer:
#   "true" would publish, "false" would make Reconcile close the PR.
begin f3e; STUB_PR=160; GIT_FAULT="diff --quiet"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_clone; run_seed
regenerate '[EVERGREEN]'
before="$(refs)"
run_detect
if [ -z "$CHANGED" ] && [ "$(grep -c . "$FAULT_LOG")" -eq 1 ] \
   && stopped_before_publish 128 "git diff --quiet" "$before"; then
  ok "f3e detect: git diff error => red, no 'changed' output (neither publish nor reconcile)"
else bad "f3e changed=<$CHANGED>; $(state)"; fi

# f3f — and its two real answers still work.
begin f3f
new_origin '[MAIN]'; make_clone
run_detect; same="$RC:$CHANGED"
regenerate '[EVERGREEN]'
run_detect; diff="$RC:$CHANGED"
if [ "$same" = "0:false" ] && [ "$diff" = "0:true" ]; then
  ok "f3f detect: identical => changed=false; different => changed=true"
else bad "f3f same=<$same> diff=<$diff> out=<$OUT>"; fi

# f3g — main HAS moved, but git fails for both sides of the comparison that should notice:
#   "empty equals empty" must not pass for "main has not moved".
begin f3g; STUB_PR=160; GIT_FAULT="rev-parse *"
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'
make_work '[EVERGREEN-v2]'
advance_main_docs
before="$(refs)"
run_step
if [ "$RC" -eq 128 ] && [ "$(grep -c . "$FAULT_LOG")" -ge 1 ] && [ "$(refs)" = "$before" ] \
   && [ "$(pushes)" -eq 0 ] && [ -z "$(pr_writes)" ]; then
  ok "f3g main-moved guard: rev-parse error => stops before publishing"
else bad "f3g fault=<$(cat "$FAULT_LOG")>; $(state)"; fi

# ---------------------------------------------------------------------------
say "-- step conditions: what still runs after an error"

# g1 — a step that stops only protects anything if the steps after it do not run. That takes
#   the right `if:` (evaluated below), order and `id:`, and no other step that writes a result
#   or runs regardless. So every line of the steps that no case runs is compared with a copy:
#   all but the bodies extracted above, comments, and the commit an action is pinned to.
#   Changing one is fine once it is clear that nothing publishes, and Reconcile does not run,
#   after an error; then update the copy.
begin g1
cat > "$ROOT/steps.want" <<'STEPS'
      - uses: actions/checkout
        with:
          fetch-depth: 0
      - name: Sync to live origin/main
        run: |
          git fetch -q origin main
          git reset --hard origin/main
      - name: Seed generated state from open evergreen branch
        id: seed
        run: |
      - name: Regenerate generated price list from OpenRouter
        run: python3 Scripts/update-price-list.py
      - name: Detect changes
        id: diff
        run: |
      - name: Validate (schema + drift vs HEAD)
        id: validate
        if: steps.diff.outputs.changed == 'true'
        run: python3 Scripts/validate-price-list.py --base HEAD
      - name: Open pull request
        if: steps.diff.outputs.changed == 'true'
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
      - name: Reconcile stale evergreen PR
        if: always() && (steps.validate.outcome == 'failure' || steps.diff.outputs.changed == 'false')
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
STEPS
steps_diff="$(awk '
  NR == FNR                    { extracted[$0] = 1; next }
  /^ *$/ || (body && /^         /) { next }            # blank, or still inside an extracted body
  /^    steps:$/               { on = 1; next }
  !on || /^ *#/                { next }
  /^      -/                   { runs = ($0 in extracted) }
  { body = (runs && /^        run: [|]$/); sub(/ +#.*/, ""); if (/uses:/) sub(/@[0-9a-f]+$/, ""); print }
' "$ROOT/extracted" "$WF" | diff "$ROOT/steps.want" - 2>&1)"; steps_rc=$?   # 0 = same; an error is not
got=""
# Columns: Regenerate, Detect, Validate, Open pull request, Reconcile.
while IFS='|' read -r ok_so_far changed validate; do
  row=""
  for step in "Regenerate generated price list from OpenRouter" "Detect changes" \
              "Validate (schema + drift vs HEAD)" "Open pull request" "Reconcile stale evergreen PR"; do
    row="$row$(step_runs "$step" "$ok_so_far" "$changed" "$validate")"
  done
  got="$got $row"
done <<'SCENARIOS'
false||skipped
true|false|skipped
true|true|success
false|true|failure
false|true|success
SCENARIOS
# In order: an error up to and including Detect (nothing may run, Reconcile included); no
# change; a validated change; validation rejected it; the publish step itself stopped.
if [ "$got" = " 00000 11001 11110 00001 00000" ] && [ "$steps_rc" -eq 0 ]; then
  ok "g1 after an error neither publish nor reconcile runs; the regular paths still do"
else bad "g1 want=< 00000 11001 11110 00001 00000> got=<$got>; steps that changed: <$steps_diff>"; fi

# ---------------------------------------------------------------------------
say "-- end to end: Seed -> regenerate -> Detect -> Open pull request"

# e1 — the livelock through the real step chain, so the Seed output that reaches the
#   publish step is the workflow's own. First run rebuilds on current main; second skips.
begin e1; STUB_PR=160
new_origin '[MAIN]'
new_branch "$MAIN_BASE" '[EVERGREEN]'; tip="$BRANCH_SHA"
advance_main_docs
make_clone; run_seed; seen1="$RC:$BRANCH_SHA"
regenerate '[EVERGREEN]'; run_detect; det1="$RC:$CHANGED"
run_step; rc1="$RC"; new="$(remote_branch_sha)"; par1="$(remote_branch_parent)"
make_clone; run_seed; seen2="$RC:$BRANCH_SHA"
regenerate '[EVERGREEN]'; run_detect; det2="$RC:$CHANGED"
run_step
if [ "$seen1" = "0:$tip" ] && [ "$det1" = "0:true" ] && [ "$rc1" -eq 0 ] && [ "$par1" = "$MAIN_NOW" ] \
   && [ "$seen2" = "0:$new" ] && [ "$det2" = "0:true" ] && [ "$RC" -eq 0 ] \
   && [ "$(remote_branch_sha)" = "$new" ] && [ "$(pushes)" -eq 1 ] && [ -z "$(pr_writes)" ] \
   && only_evergreen_written; then
  ok "e1 stale evergreen => rebuilt once on current main, then skipped; one push, no PR write"
else bad "e1 seen1=<$seen1> det1=<$det1> rc1=$rc1 par1=$par1 seen2=<$seen2> det2=<$det2>; $(state)"; fi

say ""
say "lifecycle: $PASS passed, $FAIL failed (expected $EXPECTED_PASS cases)"
[ "$FAIL" -eq 0 ] && [ "$PASS" -eq "$EXPECTED_PASS" ]
