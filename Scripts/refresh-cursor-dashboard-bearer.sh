#!/bin/bash
# Paste a fresh Cursor dashboard JWT, validate against api2.cursor.sh, write bearer file.
# Does not print the token. Exit 0 only on HTTP 200 from GetCurrentPeriodUsage.
set -euo pipefail

BEARER_DIR="${HOME}/Library/Application Support/AIPetUsage"
BEARER_FILE="${BEARER_DIR}/cursor-dashboard-bearer.txt"
ENDPOINT="https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage"

usage() {
  cat <<'EOF'
Usage:
  refresh-cursor-dashboard-bearer.sh              # macOS dialog (hidden paste)
  refresh-cursor-dashboard-bearer.sh --stdin    # read one line from stdin
  refresh-cursor-dashboard-bearer.sh --check    # test existing bearer file only

Capture JWT in Cursor: Help → Toggle Developer Tools → Network → reload Usage;
filter GetCurrentPeriodUsage → Request Headers → Authorization: Bearer <jwt>
EOF
}

normalize_token() {
  local raw="$1"
  raw="${raw//$'\r'/}"
  raw="${raw//$'\n'/}"
  raw="$(echo "$raw" | sed -E 's/^[[:space:]]+//;s/[[:space:]]+$//;s/^[Bb]earer[[:space:]]+//')"
  printf '%s' "$raw"
}

validate_token() {
  local token="$1"
  if [[ -z "$token" ]]; then
    echo "error: empty token" >&2
    return 2
  fi
  if [[ "$token" == cursor-safe-storage:* ]]; then
    echo "error: pasted encrypted state.vscdb blob; need dashboard JWT (starts with eyJ)" >&2
    return 2
  fi
  if [[ ! "$token" =~ ^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]]; then
    echo "error: does not look like a JWT (expected eyJ....)" >&2
    return 2
  fi
  if ((${#token} > 8192)); then
    echo "error: token too long" >&2
    return 2
  fi
}

# Response body path for quota JSON (private temp; not argv-visible Authorization).
QUOTA_CHECK_JSON=""
QUOTA_HDR=""
CURSOR_QUOTA_HTTP_CODE=""
# The header file holds the bearer token: remove temp files on every exit path (curl/python failure under
# set -e, Ctrl-C), not only on a normal function return.
trap 'rm -f "${QUOTA_HDR:-}" "${QUOTA_CHECK_JSON:-}"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cleanup_quota_temp() {
  [[ -n "$QUOTA_CHECK_JSON" && -f "$QUOTA_CHECK_JSON" ]] && rm -f "$QUOTA_CHECK_JSON"
  QUOTA_CHECK_JSON=""
}

fetch_status() {
  local token="$1"
  cleanup_quota_temp
  local body
  QUOTA_HDR="$(mktemp "${TMPDIR:-/tmp}/cursor-quota-hdr.XXXXXX")"
  body="$(mktemp "${TMPDIR:-/tmp}/cursor-quota-body.XXXXXX")"
  QUOTA_CHECK_JSON="$body"
  chmod 600 "$QUOTA_HDR" "$body"
  printf 'Authorization: Bearer %s\n' "$token" >"$QUOTA_HDR"
  CURSOR_QUOTA_HTTP_CODE="$(curl -q -sS -o "$body" -w '%{http_code}' -X POST "$ENDPOINT" \
    -H @"$QUOTA_HDR" \
    -H 'Content-Type: application/json' \
    -d '{}')"
  rm -f "$QUOTA_HDR"
  QUOTA_HDR=""
}

check_only() {
  if [[ ! -r "$BEARER_FILE" ]]; then
    echo "missing: $BEARER_FILE" >&2
    exit 1
  fi
  local token
  token="$(normalize_token "$(<"$BEARER_FILE")")"
  validate_token "$token" || exit 2
  fetch_status "$token"
  echo "http: $CURSOR_QUOTA_HTTP_CODE"
  if [[ "$CURSOR_QUOTA_HTTP_CODE" == "200" ]]; then
    export QUOTA_CHECK_JSON
    python3 - <<PY
import json, os
path = os.environ["QUOTA_CHECK_JSON"]
d = json.load(open(path))
pu = d.get("planUsage") or {}
print("autoPercentUsed:", pu.get("autoPercentUsed"))
print("apiPercentUsed:", pu.get("apiPercentUsed"))
PY
    cleanup_quota_temp
    exit 0
  fi
  cleanup_quota_temp
  exit 1
}

mkdir -p "$BEARER_DIR"
chmod 700 "$BEARER_DIR"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi

if [[ "${1:-}" == "--check" ]]; then
  check_only
fi

raw=""
if [[ "${1:-}" == "--stdin" ]]; then
  IFS= read -r raw || true
elif [[ "${1:-}" == "" ]]; then
  raw="$(osascript <<'APPLESCRIPT' 2>/dev/null || true
set prompt to "Paste the Cursor dashboard JWT (Network tab: GetCurrentPeriodUsage → Authorization Bearer …). Token only is fine."
try
  set dlg to display dialog prompt default answer "" with hidden answer buttons {"Cancel", "Save"} default button "Save" with title "AI Pet Usage — Cursor plan %"
  if button returned of dlg is "Cancel" then error number -128
  return text returned of dlg
on error errMsg number errNum
  if errNum is -128 then error number -128
  error errMsg number errNum
end try
APPLESCRIPT
)" || {
    echo "cancelled or dialog failed; use: $0 --stdin" >&2
    exit 1
  }
else
  echo "unknown argument (not echoed: it may be a token)" >&2
  usage >&2
  exit 2
fi

token="$(normalize_token "$raw")"
validate_token "$token" || exit 2

fetch_status "$token"
if [[ "$CURSOR_QUOTA_HTTP_CODE" != "200" ]]; then
  cleanup_quota_temp
  echo "error: api2.cursor.sh returned HTTP $CURSOR_QUOTA_HTTP_CODE (expired or wrong token?)" >&2
  exit 1
fi

if [[ -L "$BEARER_FILE" ]]; then
  echo "error: $BEARER_FILE is a symlink; refusing to write the token through it" >&2
  exit 1
fi
umask 077
printf '%s\n' "$token" >"$BEARER_FILE"
chmod 600 "$BEARER_FILE"
echo "wrote: $BEARER_FILE"
check_only