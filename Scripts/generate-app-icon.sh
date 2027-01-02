#!/bin/bash
# Builds macOS AppIcon.icns (+ small PNG marks for in-app UI) from macOS/AppIcon/app-icon-source.png.
# Called by Scripts/build-app.sh; safe to run standalone after editing the source artwork.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/macOS/AppIcon/app-icon-source.png"
OUT_ICNS="$ROOT/macOS/AppIcon/AppIcon.icns"
APPICONSET="$ROOT/macOS/AppIcon/Assets.xcassets/AppIcon.appiconset"
MARK_22="$ROOT/macOS/AppIcon/AppMark-22.png"
MARK_32="$ROOT/macOS/AppIcon/AppMark-32.png"

[ -f "$SRC" ] || { echo "generate-app-icon: missing source $SRC" >&2; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/aipet-icon.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"

# macOS .iconset naming (see `man iconutil`).
declare -a SPECS=(
    16:icon_16x16.png
    32:icon_16x16@2x.png
    32:icon_32x32.png
    64:icon_32x32@2x.png
    128:icon_128x128.png
    256:icon_128x128@2x.png
    256:icon_256x256.png
    512:icon_256x256@2x.png
    512:icon_512x512.png
    1024:icon_512x512@2x.png
)
mkdir -p "$APPICONSET"
for spec in "${SPECS[@]}"; do
    size="${spec%%:*}"
    name="${spec#*:}"
    sips -z "$size" "$size" "$SRC" --out "$iconset/$name" >/dev/null
    cp "$iconset/$name" "$APPICONSET/$name"
done

iconutil -c icns "$iconset" -o "$OUT_ICNS"

sips -z 22 22 "$SRC" --out "$MARK_22" >/dev/null
sips -z 32 32 "$SRC" --out "$MARK_32" >/dev/null

echo "generate-app-icon: $OUT_ICNS (+ AppMark PNGs)"