#!/bin/bash
# Runs the already-built usagecore-tests in parallel processes and adds up the results.
# Usage: Scripts/run-tests.sh [processes, default 8]   Exit 0 only if every process passed.
set -u
cd "$(dirname "$0")/.." || exit 2
n="${1:-8}"
[[ "$n" =~ ^[1-9][0-9]?$ ]] || { echo "usage: $0 [processes, 1-99]" >&2; exit 2; }
bin=.build/out/Products/Debug/usagecore-tests
[ -x "$bin" ] || { echo "run-tests: build first (Scripts/swiftpm.sh build)" >&2; exit 2; }
out="$(mktemp -d "${TMPDIR:-/tmp}/aipet-tests.XXXXXXXX")" || exit 2
trap 'rm -rf "${out:?}"' EXIT
pids=()
for ((i = 0; i < n; i++)); do AIPET_TEST_SHARD="$i/$n" "$bin" >"$out/$i.log" 2>&1 & pids+=($!); done
status=0
for ((i = 0; i < n; i++)); do
    wait "${pids[$i]}" || { status=1; grep -E "✗|^FAIL|Fatal" "$out/$i.log" || tail -5 "$out/$i.log"; }
    grep -qE "^(PASS|FAIL)" "$out/$i.log" || { echo "run-tests: process $i did not finish" >&2; status=1; }
done
total="$(cat "$out"/*.log | sed -nE 's/^PASS — ([0-9]+) assertions$/\1/p; s/^FAIL — .* across ([0-9]+) assertions$/\1/p' | paste -sd+ - | bc)"
tests="$(cat "$out"/*.log | grep -cE '^  ✓ ')"
[ "$tests" -gt 0 ] || status=1   # nothing ran is not a pass
[ "$status" = 0 ] && echo "PASS — $total assertions ($tests tests passed)" || echo "FAIL — $total assertions ($tests tests passed)"
exit "$status"
