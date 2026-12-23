#!/usr/bin/env bash
# Contract gate: Today-chrome split + a refresh reads only the providers it was asked for.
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
# Fail if a contract test was unregistered (suite PASS alone would not notice): each needs an exact
# "  ✓ name" line, with EngineV2 NSLog splices removed first (contract-check.sh; fixtures in project.sh).
CONTRACT_TESTS=(testTodayChromeFalseSkipsThreeLedgerWalks testPreservingTodayAnalyticsCarriesCharts testRefreshOnlyReadsRequestedProvidersButCountsAll)
if ! bash checks/efficiency-gate/contract-check.sh "$LOG" "${CONTRACT_TESTS[@]}"; then
  exit 1
fi
for t in "${CONTRACT_TESTS[@]}"; do echo "  ✓ $t"; done
grep '^PASS —' "$LOG"
echo "efficiency-gate: GREEN"
