#!/usr/bin/env bash
# Golden cases for checks/lib/verdict-parser.sh (shared with precommit-review-gate.sh).
# Strict allowlist: only an exact first-line PROCEED passes; see the parser header for the rules, the
# threat model, and the 2026-12-20 replay of 45 real reviewer outputs.
set -euo pipefail
# shellcheck source=lib/verdict-parser.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/verdict-parser.sh"

run_case() {
  local name="$1" want="$2"
  shift 2
  local got
  got="$(printf '%s\n' "$*" | parse_verdict)"
  if [ "$got" != "$want" ]; then
    echo "FAIL $name: want $want got $got" >&2
    return 1
  fi
  printf '  ok %s\n' "$name"
}

fail=0
run_case empty fix "" || fail=1
run_case preamble-then-proceed proceed $'I will read the brief.\nPROCEED\n(grok, F1): nit' || fail=1
run_case line1-proceed-then-findings proceed $'PROCEED\n(codex, F1): detail — nit' || fail=1
run_case repeated-proceed proceed $'PROCEED\nextra note\nPROCEED' || fail=1
run_case uppercase-dot-crlf proceed $'  PROCEED.\r\nnotes' || fail=1
run_case lowercase-proceed-not-verdict fix $'  proceed.\r\nnotes' || fail=1
run_case standalone-fix-only fix $'FIX\nreason' || fail=1
run_case conflict-fix-then-proceed fix $'FIX\nextra note\nPROCEED' || fail=1
run_case conflict-proceed-then-fix fix $'PROCEED\nFIX' || fail=1
run_case conflict-mixed fix $'PROCEED\nSome finding quotes verdict.\nFIX\nPROCEED' || fail=1
run_case embedded-word-not-verdict fix $'PROCEED-ish\nnot PROCEED\nnot really' || fail=1
# Fail-closed: a FIX headline anywhere wins, whatever form it takes (2026-12-20 review finding).
run_case fix-colon-headline-then-proceed fix $'FIX: two issues\n- a\n PROCEED' || fail=1
run_case bold-fix-then-proceed fix $'**FIX**\nfinding\nPROCEED' || fail=1
run_case verdict-label-fix fix $'Verdict: FIX\nfinding' || fail=1
run_case heading-fix-then-proceed fix $'## FIX\nPROCEED' || fail=1
run_case bullet-fix-line-in-proceed fix $'PROCEED\n- Fix: add the null case' || fail=1
run_case fix-dash-headline fix $'FIX — blocking\nPROCEED' || fail=1
run_case bold-proceed proceed $'**PROCEED**\n(codex, F1): nit' || fail=1
run_case verdict-label-proceed-not-exact fix $'Verdict: PROCEED\nnotes' || fail=1
run_case fixing-word-not-verdict proceed $'Fixing context first.\nPROCEED' || fail=1
run_case proceed-with-qualifier-not-verdict fix $'PROCEED with nits' || fail=1
run_case bold-label-colon-inside-fix fix $'**Verdict:** FIX\nPROCEED' || fail=1
run_case bold-label-colon-outside-fix fix $'**Verdict**: FIX\nPROCEED' || fail=1
run_case numbered-fix fix $'1. FIX\nPROCEED' || fail=1
run_case bracket-fix fix $'[FIX]\nPROCEED' || fail=1
run_case paren-fix fix $'(FIX)\nPROCEED' || fail=1
run_case emdash-label-fix fix $'Verdict — FIX\nPROCEED' || fail=1
run_case final-verdict-label-fix fix $'Final verdict: FIX\nPROCEED' || fail=1
run_case bullet-dot-fix fix $'• FIX\nPROCEED' || fail=1
run_case bold-label-colon-inside-proceed-not-exact fix $'**Verdict:** PROCEED\nnotes' || fail=1
run_case bold-label-colon-outside-proceed-not-exact fix $'**Verdict**: PROCEED\nnotes' || fail=1
run_case decision-label-fix fix $'Decision: FIX\nPROCEED' || fail=1
run_case my-verdict-is-fix fix $'My verdict is FIX\nPROCEED' || fail=1
run_case review-verdict-label-fix fix $'Review verdict: FIX\nPROCEED' || fail=1
run_case result-label-fix fix $'Result: FIX\nPROCEED' || fail=1
run_case do-not-proceed-not-verdict fix $'DO NOT PROCEED' || fail=1
run_case crlf-bom-proceed proceed $'\xef\xbb\xbfPROCEED\r\nnotes' || fail=1
run_case quoted-proceed-after-do-not fix $'DO NOT PROCEED\n> PROCEED' || fail=1
run_case checkbox-unchecked-proceed-checked-fix fix $'- [ ] PROCEED\n- [x] FIX' || fail=1
run_case checkbox-checked-fix-first fix $'- [x] FIX\n- [ ] PROCEED' || fail=1
run_case reversal-later-fix fix $'PROCEED\nOn reflection: FIX' || fail=1
run_case status-label-fix fix $'Status: FIX\nPROCEED' || fail=1
run_case enumerated-fix fix $'F1: FIX\nPROCEED' || fail=1
run_case concatenated-reviewer-fix fix $'PROCEED\nCodex verdict: FIX' || fail=1
run_case strikethrough-proceed fix $'~~PROCEED~~' || fail=1
run_case questioned-proceed fix $'PROCEED?' || fail=1
run_case lowercase-fix-word-in-prose proceed $'PROCEED\nno need to fix anything here' || fail=1
# Round-4 bypasses: the verdict line must be exactly PROCEED; mixed-case Fix at a line's end also blocks.
run_case checkbox-mixedcase-fix-first fix $'- [x] Fix\n- [ ] PROCEED' || fail=1
run_case checkbox-proceed-then-mixedcase-fix fix $'- [ ] PROCEED\n- [x] Fix' || fail=1
run_case later-lowercase-label-fix fix $'PROCEED\nCodex verdict: fix' || fail=1
run_case later-reflection-mixedcase-fix fix $'PROCEED\nOn reflection: Fix.' || fail=1
run_case proceed-with-cross-mark fix $'PROCEED ❌' || fail=1
run_case single-tilde-proceed fix $'~PROCEED~' || fail=1
run_case bang-proceed fix $'!PROCEED' || fail=1
run_case non-latin-negation-proceed fix $'不可 PROCEED' || fail=1
run_case quoted-proceed-then-rework fix $'> PROCEED\nneeds rework' || fail=1
run_case later-fixes-required fix $'PROCEED\nFIXES REQUIRED: two items' || fail=1
run_case wrapped-lowercase-proceed fix $'I do not think it is safe to\nproceed.' || fail=1
run_case backtick-proceed proceed $'`PROCEED`\nnotes' || fail=1
run_case fixed-word-in-approval proceed $'PROCEED\nThe earlier issue is FIXED.' || fail=1
run_case later-final-verdict-midline-fix fix $'PROCEED\nFinal verdict: Fix — blocking issues remain' || fail=1
run_case later-reflection-midline-fix fix $'PROCEED\nOn reflection: Fix required.' || fail=1
run_case fix-underscore-token fix $'PROCEED\nFIX_REQUIRED' || fail=1
run_case preamble-mentions-proceed-overblocks fix $'I will proceed to review.\nPROCEED' || fail=1
run_case bold-proceed-then-period proceed $'**PROCEED**.\nnotes' || fail=1
run_case mixedcase-fixes-headline-then-proceed fix $'Fixes: two issues\n- a\nPROCEED' || fail=1
run_case later-checked-box-mixedcase-fix fix $'PROCEED\n- [x] Fix the null case' || fail=1
run_case later-verdict-is-mixedcase-fix fix $'PROCEED\nMy final verdict is Fix — blocking issues remain' || fail=1
run_case later-label-plural-fixes fix $'PROCEED\nFinal verdict: Fixes required before merge' || fail=1
run_case later-line-ends-plural-fixes fix $'PROCEED\nThis still needs two Fixes' || fail=1
run_case later-recommendation-label-fix fix $'PROCEED\nRecommendation: Fix before merge' || fail=1
# Documented known limit (pinned so it stays explicit): a mid-line, non-uppercase fix with no
# verdict-type label passes.
run_case known-limit-unlabelled-reversal proceed $'PROCEED\nThis needs a fix before merge.' || fail=1

if [ "$fail" -ne 0 ]; then
  echo 'review-verdict-fixtures: RED' >&2
  exit 1
fi
echo 'review-verdict-fixtures: GREEN'