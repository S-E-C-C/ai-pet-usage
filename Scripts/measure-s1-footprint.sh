#!/usr/bin/env bash
# Measure S1 phys_footprint (Activity Monitor «Memory») for an isolated app instance.
#
# Scenario (docs/EFFICIENCY_PROGRAM.md): monitor-only, dashboard closed, default providers,
# idle after first refresh + settle.
#
# Usage:
#   bash Scripts/measure-s1-footprint.sh
#   S1_BUDGET_MB=100 bash Scripts/measure-s1-footprint.sh   # exit 1 if over budget
#   SKIP_APP_BUILD=0 bash Scripts/measure-s1-footprint.sh     # force bundle rebuild
#
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUDGET_MB="${S1_BUDGET_MB:-}"
SETTLE_SEC="${AIPET_S1_SETTLE_SEC:-10}"
DATA_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aipet-s1-XXXXXX")"
OUT_JSON="${S1_OUT_JSON:-$DATA_DIR/footprint.json}"
trap 'rm -rf "$DATA_DIR"' EXIT

mkdir -p "$DATA_DIR"
cat >"$DATA_DIR/settings.json" <<'JSON'
{
  "appMode": "monitorOnly",
  "usageMonitorWelcomeAcknowledged": true,
  "notificationsEnabled": false,
  "core": {
    "enabledProviders": ["codex", "claude-code", "grok-code", "cursor-ide"]
  }
}
JSON

echo "S1: data dir $DATA_DIR"
if [ "${SKIP_APP_BUILD:-1}" != "1" ]; then
  echo "S1: building app bundle (SKIP_WIDGET=1)…"
  SKIP_WIDGET=1 bash Scripts/build-app.sh
fi

APP_BIN="$ROOT/dist/AI Pet Usage.app/Contents/MacOS/AI Pet Usage"
if [ ! -x "$APP_BIN" ]; then
  echo "S1: building debug AIPetUsage via SwiftPM…" >&2
  Scripts/swiftpm.sh build --product AIPetUsage >/dev/null
  APP_BIN="$(Scripts/swiftpm.sh build --show-bin-path 2>/dev/null)/AIPetUsage"
fi
[ -x "$APP_BIN" ] || { echo "S1: no runnable AIPetUsage binary" >&2; exit 1; }

export AIPET_DATA_DIR="$DATA_DIR"
export AIPET_S1_FOOTPRINT=1
export AIPET_S1_FOOTPRINT_OUT="$OUT_JSON"
export AIPET_S1_SETTLE_SEC="$SETTLE_SEC"
export AIPET_S1_EXIT=1

echo "S1: launching ($SETTLE_SEC s settle)…"
"$APP_BIN" >/dev/null 2>"$DATA_DIR/stderr.log" &
PID=$!
wait "$PID" 2>/dev/null || true

if [ ! -f "$OUT_JSON" ]; then
  echo "S1: no footprint JSON (see $DATA_DIR/stderr.log)" >&2
  tail -20 "$DATA_DIR/stderr.log" >&2 || true
  exit 1
fi

MB="$(python3 -c "import json,sys; print(f\"{json.load(open(sys.argv[1]))['phys_footprint_mb']:.2f}\")" "$OUT_JSON")"
BYTES="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['phys_footprint_bytes'])" "$OUT_JSON")"
echo "S1_RESULT phys_footprint_mb=$MB bytes=$BYTES path=$OUT_JSON"
cat "$OUT_JSON"

if [ -n "$BUDGET_MB" ]; then
  python3 -c "
import json, sys
mb = json.load(open(sys.argv[1]))['phys_footprint_mb']
budget = float(sys.argv[2])
if mb > budget:
    print(f'S1 GATE RED: {mb:.1f} MB > budget {budget} MB', file=sys.stderr)
    sys.exit(1)
print(f'S1 GATE GREEN: {mb:.1f} MB <= {budget} MB')
" "$OUT_JSON" "$BUDGET_MB"
fi