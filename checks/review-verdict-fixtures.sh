#!/usr/bin/env bash
# Golden cases for checks/lib/verdict-parser.sh (shared with precommit-review-gate.sh).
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
run_case normalized-case-dot-crlf proceed $'  proceed.\r\nnotes' || fail=1
run_case standalone-fix-only fix $'FIX\nreason' || fail=1
run_case conflict-fix-then-proceed fix $'FIX\nextra note\nPROCEED' || fail=1
run_case conflict-proceed-then-fix fix $'PROCEED\nFIX' || fail=1
run_case conflict-mixed fix $'PROCEED\nSome finding quotes verdict.\nFIX\nPROCEED' || fail=1
run_case embedded-word-not-verdict fix $'PROCEED-ish\nnot PROCEED\nnot really' || fail=1

if [ "$fail" -ne 0 ]; then
  echo 'review-verdict-fixtures: RED' >&2
  exit 1
fi
echo 'review-verdict-fixtures: GREEN'