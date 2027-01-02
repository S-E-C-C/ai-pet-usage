#!/bin/bash
# Forces macOS to pick up a new AppIcon / Assets.car on Launchpad and Finder.
# Usage: Scripts/refresh-launchpad-icon.sh [/Applications/AI\ Pet\ Usage.app]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-/Applications/AI Pet Usage.app}"
DIST_APP="$ROOT/dist/AI Pet Usage.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

[ -d "$APP" ] || { echo "refresh-launchpad-icon: missing app bundle: $APP" >&2; exit 1; }
[ -x "$LSREGISTER" ] || { echo "refresh-launchpad-icon: lsregister not found" >&2; exit 1; }

# Dev builds register dist/ too; Launchpad can keep showing a stale tile for that path.
if [ -d "$DIST_APP" ] && [ "$APP" != "$DIST_APP" ]; then
  "$LSREGISTER" -u "$DIST_APP" >/dev/null 2>&1 || true
  echo "Unregistered dev bundle (keeps Launchpad from pinning dist/): $DIST_APP"
fi

"$LSREGISTER" -kill -r -domain local -domain system -domain user >/dev/null 2>&1 || true
sleep 1
"$LSREGISTER" -f -R -trusted "$APP" >/dev/null 2>&1
touch "$APP/Contents/Info.plist" "$APP"
qlmanage -r cache >/dev/null 2>&1 || true
rm -rf "$HOME/Library/Caches/com.apple.iconservices.store" 2>/dev/null || true
killall Dock 2>/dev/null || true
killall Finder 2>/dev/null || true
if command -v tccutil >/dev/null 2>&1; then
  bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
  if [ -n "$bid" ]; then
    tccutil reset UserNotifications "$bid" >/dev/null 2>&1 || true
    echo "Reset Notification permission cache for $bid (re-allow alerts in System Settings if needed)."
  fi
fi
killall usernotificationsd 2>/dev/null || true
killall NotificationCenter 2>/dev/null || true
echo "Refreshed launcher icon for: $APP"
echo "Open Launchpad in a few seconds. If the old tile remains, remove any duplicate \"AI Pet Usage\" tile and keep the one under Applications."