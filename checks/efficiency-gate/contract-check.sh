#!/usr/bin/env bash
# Usage: contract-check.sh LOG TEST_NAME...
# Exits 0 only if every TEST_NAME has an exact passing line "  ✓ TEST_NAME" in the usagecore-tests log.
# The harness prints "  ✓ name" only when the test had no failures. NSLog output (EngineV2) can splice
# into the middle of a line; those fragments ("YYYY-MM-DD HH:MM:SS.mmm usagecore-tests[pid:tid] ...\n")
# are removed first so the split line is rejoined.
set -euo pipefail
LOG="$1"
shift
[ "$#" -gt 0 ] || { echo "contract-check: no test names given" >&2; exit 2; }
CLEAN="$(perl -0pe 's/\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+(?:[+-]\d{4})? usagecore-tests\[\d+:\d+\] [^\n]*\n//g' "$LOG")"
missing=0
for t in "$@"; do
  # Here-string, not a pipe: with pipefail, `grep -q` exiting early would SIGPIPE the writer on a large log.
  if ! grep -qxF -- "  ✓ $t" <<<"$CLEAN"; then
    echo "efficiency-gate: contract test $t did not run/pass" >&2
    missing=1
  fi
done
exit "$missing"
