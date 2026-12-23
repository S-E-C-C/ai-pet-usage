#!/usr/bin/env bash
# Measure S1 phys_footprint (Activity Monitor «Memory») for an isolated app instance.
#
# Scenario (docs/EFFICIENCY_PROGRAM.md): monitor-only, dashboard closed, default providers,
# idle after first refresh + settle.
#
# Usage:
#   bash Scripts/measure-s1-footprint.sh
#   S1_BUDGET_MB=100 bash Scripts/measure-s1-footprint.sh   # exit 1 if over budget (release builds only)
#   SKIP_APP_BUILD=0 bash Scripts/measure-s1-footprint.sh     # force bundle rebuild
#
# The JSON is kept in checks/.artifacts/ (gitignored) after the temp data dir is removed;
# S1_OUT_JSON overrides the path (a relative path is taken from the repo root). With S1_BUDGET_MB set: release is enforced
# (exit 1 if over), an explicit debug build is skipped (exit 0, not authoritative), and missing or
# unknown build_config, or an empty ledger, is a measurement error (exit 2). docs/EFFICIENCY_PROGRAM.md
#
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Set-but-empty is an error, not "no budget": an empty CI variable must not silently disable the gate.
BUDGET_MB="${S1_BUDGET_MB-}"
if [ "${S1_BUDGET_MB+set}" = set ] && ! python3 -c 'import math,sys; v=float(sys.argv[1]); sys.exit(0 if math.isfinite(v) and v > 0 else 1)' "$BUDGET_MB" 2>/dev/null; then
  echo "S1 ERROR: S1_BUDGET_MB=$BUDGET_MB is not a positive number" >&2; exit 2
fi
SETTLE_SEC="${AIPET_S1_SETTLE_SEC:-10}"
DATA_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aipet-s1-XXXXXX")"
trap 'rm -rf "$DATA_DIR"' EXIT
OUT_JSON="${S1_OUT_JSON:-$ROOT/checks/.artifacts/s1-footprint-$(date -u +%Y%m%dT%H%M%SZ).json}"
case "$OUT_JSON" in /*) ;; *) OUT_JSON="$ROOT/$OUT_JSON" ;; esac
mkdir -p "$(dirname "$OUT_JSON")"
rm -f "$OUT_JSON"
touch "$OUT_JSON" 2>/dev/null || { echo "S1 ERROR: cannot write $OUT_JSON" >&2; exit 2; }   # before launch
rm -f "$OUT_JSON"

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

APP_BIN="$ROOT/dist/AI Pet Usage.app/Contents/MacOS/AIPetUsage"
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

# Enrich the app-written JSON with facts only the harness knows. The event count comes from the database.
GIT_REV="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
GIT_DIRTY="$([ -n "$(git status --porcelain 2>/dev/null)" ] && echo true || echo false)"
python3 - "$OUT_JSON" "$APP_BIN" "$DATA_DIR/usage.sqlite" "$DATA_DIR/settings.json" "$GIT_REV" "$GIT_DIRTY" <<'PY'
import hashlib, json, os, sqlite3, sys
out, binary, ledger, settings, rev, dirty = sys.argv[1:7]
d = json.load(open(out))
d["binary_sha256"] = hashlib.sha256(open(binary, "rb").read()).hexdigest()
lines = None  # null = no database at all (distinct from an empty one)
if os.path.exists(ledger):
    lines = sqlite3.connect(ledger).execute("SELECT count(*) FROM events").fetchone()[0]
d["ledger_event_lines"] = lines
d["binary_mtime"] = int(os.path.getmtime(binary))
d["checkout_git_rev"] = rev  # the checkout running this script, not necessarily the binary's source
d["checkout_git_dirty"] = dirty == "true"
d["fixture_seed"] = None  # no seeded fixture yet: the ledger is built from this machine's provider logs
d["providers"] = json.load(open(settings)).get("core", {}).get("enabledProviders")
with open(out, "w") as f:
    json.dump(d, f, indent=2, sort_keys=True)
PY

MB="$(python3 -c "import json,sys; print(f\"{json.load(open(sys.argv[1]))['phys_footprint_mb']:.2f}\")" "$OUT_JSON")"
BYTES="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['phys_footprint_bytes'])" "$OUT_JSON")"
echo "S1_RESULT phys_footprint_mb=$MB bytes=$BYTES path=$OUT_JSON"
cat "$OUT_JSON"

if [ -n "$BUDGET_MB" ]; then
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
mb = d['phys_footprint_mb']
budget = float(sys.argv[2])
cfg = d.get('build_config')
if cfg == 'debug':
    print(f'S1 budget not enforced: build_config=debug (release only), {mb:.1f} MB')
    sys.exit(0)
if cfg != 'release':
    print(f'S1 ERROR: build_config={cfg!r}; rebuild with SKIP_APP_BUILD=0', file=sys.stderr)
    sys.exit(2)
if not d.get('ledger_event_lines'):
    print(f'S1 ERROR: ledger_event_lines={d.get(\"ledger_event_lines\")!r}; nothing was ingested', file=sys.stderr)
    sys.exit(2)
if mb > budget:
    print(f'S1 GATE RED: {mb:.1f} MB > budget {budget} MB', file=sys.stderr)
    sys.exit(1)
print(f'S1 GATE GREEN: {mb:.1f} MB <= {budget} MB')
" "$OUT_JSON" "$BUDGET_MB"
fi