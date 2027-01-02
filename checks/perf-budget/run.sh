#!/usr/bin/env bash
# Perf budget: release aipet + app against a generated 157 MB fake-log corpus in a throwaway home
# (CFFIXED_USER_HOME, so real logs are never read). Fails if any number in ./budgets is exceeded,
# or if the corpus did not ingest exactly the expected 54,000 records.
#   saved = `aipet status` (reads stored numbers)      warm = `aipet status --refresh`, nothing new
#   cold  = first `aipet status --refresh` from empty  app  = menu-bar app, idle 15 s after its first refresh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
EXPECTED_EVENTS=54000
# Read every limit up front (not in a subshell), so a missing or non-numeric one stops the gate here.
for k in saved_ms saved_mb warm_ms warm_mb cold_ms cold_mb app_settled_mb app_peak_mb; do
  v=$(awk -v k="$k" '$1==k {print $2}' checks/perf-budget/budgets)
  [[ "$v" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "✗ perf-budget: '$k' missing or not a number in budgets" >&2; exit 1; }
  printf -v "LIMIT_$k" '%s' "$v"
done

Scripts/swiftpm.sh build -c release --product aipet >/dev/null
Scripts/swiftpm.sh build -c release --product AIPetUsage >/dev/null
BIN="$(Scripts/swiftpm.sh build -c release --show-bin-path 2>/dev/null)"
CLI="$BIN/aipet"; APP="$BIN/AIPetUsage"
[ -x "$CLI" ] && [ -x "$APP" ] || { echo "✗ perf-budget: release binaries missing in $BIN" >&2; exit 1; }

W="$(mktemp -d "${TMPDIR:-/tmp}/aipet-perf-XXXXXX")"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/data" "$W/appdata"
python3 checks/perf-budget/gen-corpus.py "$W/home"
printf '{"core":{"enabledProviders":["codex","claude-code"]}}' >"$W/data/settings.json"
iso() { env CFFIXED_USER_HOME="$W/home" HOME="$W/home" MallocSpaceEfficient=1 "$@"; }

# One timed CLI run → prints "<ms> <mb>"; stdout kept in $W/out.txt.
measure() {
  iso AIPET_DATA_DIR="$W/data" /usr/bin/time -l "$CLI" "$@" >"$W/out.txt" 2>"$W/time.txt" \
    || { echo "✗ perf-budget: aipet $* failed" >&2; cat "$W/time.txt" >&2; exit 1; }
  awk '/ real /{ms=$1*1000} /peak memory footprint/{mb=$1/1048576} END {printf "%.0f %.1f\n", ms, mb}' "$W/time.txt"
}
median3() { sort -n | sed -n 2p; }   # middle of three values

bad=0
check() {  # name value limit unit
  if awk -v v="$2" -v l="$3" 'BEGIN {exit !(v > l)}'; then
    echo "✗ perf-budget: $1 $2 $4 > limit $3 $4" >&2; bad=1
  else
    echo "perf-budget: $1 $2 $4 (limit $3)"
  fi
}

read -r cold_ms cold_mb < <(measure status --refresh)
ins=$(sed -n 's/.*+\([0-9][0-9]*\) events.*/\1/p' "$W/out.txt" | head -1)
[ "$ins" = "$EXPECTED_EVENTS" ] || { echo "✗ perf-budget: cold refresh ingested '${ins:-?}' events, expected $EXPECTED_EVENTS" >&2; bad=1; }
w1=$(measure status --refresh); w2=$(measure status --refresh); w3=$(measure status --refresh)
grep -q '+0 events' "$W/out.txt" || { echo "✗ perf-budget: warm refresh found new events" >&2; bad=1; }
s1=$(measure status); s2=$(measure status); s3=$(measure status)
warm_ms=$(printf '%s\n' "$w1" "$w2" "$w3" | awk '{print $1}' | median3)
warm_mb=$(printf '%s\n' "$w1" "$w2" "$w3" | awk '{print $2}' | median3)
saved_ms=$(printf '%s\n' "$s1" "$s2" "$s3" | awk '{print $1}' | median3)
saved_mb=$(printf '%s\n' "$s1" "$s2" "$s3" | awk '{print $2}' | median3)

check saved_ms "$saved_ms" "$LIMIT_saved_ms" ms;  check saved_mb "$saved_mb" "$LIMIT_saved_mb" MB
check warm_ms "$warm_ms" "$LIMIT_warm_ms" ms;     check warm_mb "$warm_mb" "$LIMIT_warm_mb" MB
check cold_ms "$cold_ms" "$LIMIT_cold_ms" ms;     check cold_mb "$cold_mb" "$LIMIT_cold_mb" MB

# App: S1FootprintReporter writes phys_footprint after a 15 s settle, then quits. Each attempt starts from an
# empty data dir. A busy machine can push one reading over, so an over-limit result is measured once more and
# only fails if the second attempt is over too (a real regression is over both times).
measure_app() {
  rm -rf "$W/appdata" "$W/s1.json"; mkdir -p "$W/appdata"
  printf '{"appMode":"monitorOnly","usageMonitorWelcomeAcknowledged":true,"notificationsEnabled":false,"core":{"enabledProviders":["codex","claude-code"]}}' >"$W/appdata/settings.json"
  iso AIPET_DATA_DIR="$W/appdata" AIPET_S1_FOOTPRINT=1 AIPET_S1_FOOTPRINT_OUT="$W/s1.json" \
    AIPET_S1_SETTLE_SEC=15 AIPET_S1_EXIT=1 /usr/bin/time -l "$APP" >/dev/null 2>"$W/app.txt" &
  local pid=$!
  ( sleep 60; kill "$pid" 2>/dev/null ) & local guard=$!
  wait "$pid" || true
  kill "$guard" 2>/dev/null || true
  wait "$guard" 2>/dev/null || true
  [ -s "$W/s1.json" ] || { echo "✗ perf-budget: app wrote no footprint (hung or crashed)" >&2; tail -5 "$W/app.txt" >&2; exit 1; }
  app_settled=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["build_config"]=="release", d; print(format(d["phys_footprint_mb"], ".1f"))' "$W/s1.json")
  app_peak=$(awk '/peak memory footprint/{printf "%.1f", $1/1048576}' "$W/app.txt"); app_peak=${app_peak:-999}
  app_events=$(sqlite3 "$W/appdata/usage-index.sqlite" 'select count(*) from events' 2>/dev/null || echo "?")
}
over() { awk -v v="$1" -v l="$2" 'BEGIN {exit !(v > l)}'; }
measure_app
if over "$app_settled" "$LIMIT_app_settled_mb" || over "$app_peak" "$LIMIT_app_peak_mb"; then
  echo "perf-budget: app attempt 1 over a limit (settled $app_settled MB, peak $app_peak MB) — measuring again"
  measure_app
fi
[ "$app_events" = "$EXPECTED_EVENTS" ] || { echo "✗ perf-budget: app ingested '$app_events' events, expected $EXPECTED_EVENTS" >&2; bad=1; }
check app_settled_mb "$app_settled" "$LIMIT_app_settled_mb" MB
check app_peak_mb "$app_peak" "$LIMIT_app_peak_mb" MB
exit "$bad"
