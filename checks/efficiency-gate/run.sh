#!/usr/bin/env bash
# Contract gate: Today-chrome split + monotonic append (OpenBot-style hot path).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

echo "efficiency-gate: build usagecore-tests"
Scripts/swiftpm.sh build --product usagecore-tests >/dev/null

echo "efficiency-gate: run usagecore-tests (harness has no per-suite filter)"
# Always executes: this gate exists to run the Today-chrome contract tests, so it
# ignores SKIP_USAGE_TESTS_RUN (which only governs checks/project.sh).
LOG="$(mktemp "${TMPDIR:-/tmp}/efficiency-gate-XXXXXX")"
trap 'rm -f "$LOG"' EXIT
if ! Scripts/swiftpm.sh run usagecore-tests >"$LOG" 2>&1 || ! grep -q '^PASS —' "$LOG"; then
  tail -40 "$LOG" >&2
  echo "efficiency-gate: usagecore-tests failed" >&2
  exit 1
fi
# Fail if a contract test was unregistered (suite PASS alone would not notice).
for t in testTodayChromeFalseSkipsThreeLedgerWalks testPreservingTodayAnalyticsCarriesCharts testMonotonicAppendSkipsFullSort; do
  # EngineV2 NSLog can splice into the `✓` line for testMonotonicAppendSkipsFullSort; match stable suffix.
  needle="$t"
  case "$t" in
    testTodayChromeFalseSkipsThreeLedgerWalks) needle=SkipsThreeLedgerWalks ;;
    testMonotonicAppendSkipsFullSort) needle=AppendSkipsFullSort ;;
    testPreservingTodayAnalyticsCarriesCharts) needle=CarriesCharts ;;
  esac
  if ! grep -qF "$needle" "$LOG"; then
    echo "efficiency-gate: contract test $t did not run/pass" >&2
    exit 1
  fi
  echo "  ✓ $t"
done
grep '^PASS —' "$LOG"
echo "efficiency-gate: GREEN"
