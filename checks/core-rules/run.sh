#!/usr/bin/env bash
# Core rules for staged Sources/UsageCore/*.swift (reads the index, like size-budget):
#  1. no force unwrap (`x!`, `try!`, `as!`) without a same-line `// unwrap-ok: <why>` note
#     (comments and string literals are ignored)
#  2. no whole-file read without a same-line `// bounded: <why>` note
#  3. no UI framework import, except the two AppKit files listed below
set -euo pipefail
cd "$(dirname "$0")/../.."
appkit_ok=" Sources/UsageCore/Appearance.swift Sources/UsageCore/MenuPanelMetrics.swift "
bad=0; files=0
while IFS= read -r -d '' f; do
  files=$((files + 1))
  # `|| true`: grep exits 1 on no match, which must not abort the scan under set -e/pipefail.
  hits=$(git show ":$f" | awk -v F="$f" '
    { line=$0; raw=$0
      gsub(/\\"/, "", line); gsub(/"[^"]*"/, "\"\"", line)   # blank string literals
      sub(/\/\/.*/, "", line)                                # drop line comments
      if ((line ~ /(try|as)!/ || line ~ /[A-Za-z0-9_)\]]![^=]/ || line ~ /[A-Za-z0-9_)\]]!$/) && raw !~ /\/\/ unwrap-ok: [^ ]/)
        printf "%s:%d: force unwrap: %s\n", F, NR, raw
      if (line ~ /(Data|String)\(contentsOf|readToEnd\(|readDataToEndOfFile/ && raw !~ /\/\/ bounded: [^ ]/)
        printf "%s:%d: whole-file read without // bounded: note: %s\n", F, NR, raw
      if (line ~ /^[ \t]*(@[A-Za-z_]+[ \t]+)*import[ \t]+(SwiftUI|UIKit|WidgetKit|AppKit|Cocoa)([ \t.]|$)/)
        printf "%s:%d: UI import: %s\n", F, NR, raw
    }' || true)
  if [ -n "$hits" ]; then
    case "$appkit_ok" in *" $f "*) hits=$(printf '%s\n' "$hits" | grep -v ": UI import: import AppKit" || true) ;; esac
  fi
  if [ -n "$hits" ]; then printf '✗ %s\n' "$hits" >&2; bad=1; fi
done < <(git ls-files -z -- 'Sources/UsageCore/*.swift')
[ "$files" -gt 0 ] || { echo "core-rules: scanned 0 files — file list is broken" >&2; exit 1; }
echo "core-rules: scanned $files UsageCore files"
exit "$bad"
