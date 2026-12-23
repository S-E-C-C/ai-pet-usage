#!/usr/bin/env bash
# Golden cases for checks/efficiency-gate/contract-check.sh: exact "  ✓ name" lines, NSLog splices
# rejoined, and no credit for a name fragment that only appears elsewhere in the log.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/contract-fixtures-XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
T=(testTodayChromeFalseSkipsThreeLedgerWalks testPreservingTodayAnalyticsCarriesCharts testRefreshOnlyReadsRequestedProvidersButCountsAll)
NS='2026-12-20 21:31:16.215 usagecore-tests[60930:12595355] EngineV2 MotionController NaN recovered (#1)'
fail=0
run_case() {
  local name="$1" want="$2" body="$3" got=0
  printf '%b' "$body" >"$TMP/$name.log"
  bash "$DIR/contract-check.sh" "$TMP/$name.log" "${T[@]}" 2>/dev/null || got=$?
  [ "$got" -ne 0 ] && got=fail || got=pass
  if [ "$got" != "$want" ]; then echo "FAIL $name: want $want got $got" >&2; fail=1; else printf '  ok %s\n' "$name"; fi
}
run_case all-pass pass '  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testPreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\nPASS — 3 assertions\n'
run_case nslog-splits-name pass "  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testPreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReads${NS}\nRequestedProvidersButCountsAll\nPASS — 3 assertions\n"
run_case nslog-own-line pass "${NS}\n  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testPreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\n"
run_case unregistered-other-test-name fail '  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testOtherSuitePreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\n'
run_case unregistered-name-in-nslog fail "  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\n2026-12-20 21:31:16.215 usagecore-tests[1:2] testPreservingTodayAnalyticsCarriesCharts\n"
run_case failed-test-line fail '  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✗ testPreservingTodayAnalyticsCarriesCharts — boom\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\n'
run_case empty-log fail ''
run_case nslog-tz-suffix-splice pass "  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n  ✓ testPreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReads2026-12-20 21:31:16.215123+0900 usagecore-tests[1:2] EngineV2 x\nRequestedProvidersButCountsAll\n"
if bash "$DIR/contract-check.sh" "$TMP/empty-log.log" 2>/dev/null; then echo "FAIL no-names: want fail got pass" >&2; fail=1; else printf '  ok no-names\n'; fi
# Large log with an early match: a piped `grep -q` under pipefail SIGPIPEs the writer and false-fails.
{ printf '  ✓ testTodayChromeFalseSkipsThreeLedgerWalks\n'; i=0; while [ $i -lt 40000 ]; do printf '  ✓ testFiller%06d\n' $i; i=$((i + 1)); done
  printf '  ✓ testPreservingTodayAnalyticsCarriesCharts\n  ✓ testRefreshOnlyReadsRequestedProvidersButCountsAll\n'; } >"$TMP/big.log"
if bash "$DIR/contract-check.sh" "$TMP/big.log" "${T[@]}" 2>/dev/null; then printf '  ok large-log-early-match\n'
else echo "FAIL large-log-early-match: want pass got fail" >&2; fail=1; fi
if [ "$fail" -ne 0 ]; then echo 'contract-fixtures: RED' >&2; exit 1; fi
echo 'contract-fixtures: GREEN'
