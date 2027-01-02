#!/usr/bin/env bash
# Notification Center keeps its own app-icon cache (separate from Finder / Launchpad).
# After changing AppIcon.icns, run this once, then log out or reboot on macOS 26.4+.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-/Applications/AI Pet Usage.app}"
ME="$(id -u)"

[ -d "$APP" ] || { echo "reset-notification-icon-cache: missing $APP" >&2; exit 1; }

echo "Stopping AI Pet Usage …"
pkill -U "$ME" -x AIPetUsage 2>/dev/null || true
pkill -U "$ME" -x AIPetUsageWidgetExtension 2>/dev/null || true
sleep 1

# Custom Finder overlay (Icon\\r) is not what Notification Center reads on recent macOS;
# drop it so Launch Services uses Contents/Resources/AppIcon.icns.
while IFS= read -r -d '' f; do
  echo "Removing custom icon overlay: $f"
  rm -f "$f"
done < <(find "$APP" -maxdepth 1 -name 'Icon*' -print0 2>/dev/null)

BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ -n "$BID" ] && command -v tccutil >/dev/null 2>&1; then
  echo "Resetting UserNotifications TCC for $BID …"
  tccutil reset UserNotifications "$BID" >/dev/null 2>&1 || true
fi

NOTED_DB="$HOME/Library/Group Containers/group.com.apple.usernoted/db2"
if [ -d "$NOTED_DB" ]; then
  echo "Clearing usernoted database (notification history + icon cache) …"
  rm -f "$NOTED_DB/db" "$NOTED_DB/db-shm" "$NOTED_DB/db-wal"
fi

rm -rf "$HOME/Library/Caches/com.apple.iconservices.store" 2>/dev/null || true
"$ROOT/Scripts/refresh-launchpad-icon.sh" "$APP" || true

killall usernotificationsd 2>/dev/null || true
killall NotificationCenter 2>/dev/null || true
killall iconservicesagent 2>/dev/null || true

echo ""
echo "Done. On macOS 27, the small notification icon usually updates only after a full"
echo "log out or restart. Then open the app and re-allow notifications in System Settings."
echo "  open \"$APP\""