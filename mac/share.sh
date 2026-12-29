#!/bin/bash
# Makes build/Antcloud-for-Mac.dmg from the built app, to give to someone else.
# Needs dmgbuild; the first run puts it into build/dmg-tools. That takes Python 3.10
# or later, and macOS brings an older one: brew install python
set -euo pipefail
cd "$(dirname "$0")"
app="build/app.noindex/Antcloud.app"
out="build/Antcloud-for-Mac.dmg"
tools="build/dmg-tools"
work="build/dmg.noindex"

[[ -d "$app" ]] || { echo "Build the app first: ./build.sh" >&2; exit 1; }
codesign --verify --deep --strict "$app"
# Before 1.6.7 the picture stays away in the Finder of macOS 26.2 and later.
if ! "$tools/bin/pip" show dmgbuild 2>/dev/null | grep -qx "Version: 1.6.7"; then
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' || { echo "Python 3.10 or later is needed. Run: brew install python" >&2; exit 1; }
    python3 -m venv "$tools"
    "$tools/bin/pip" -q install 'dmgbuild==1.6.7'
fi

rm -rf "$work" && mkdir -p "$work"
xcrun swift app/scripts/dmg-background.swift "$work/background.png" "$work/background@2x.png"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/background.tiff" >/dev/null 2>&1
rm -f "$out"
"$tools/bin/dmgbuild" -s app/scripts/dmg-settings.py -D app="$app" -D background="$work/background.tiff" -D icon="$app/Contents/Resources/AppIcon.icns" \
    -D readme="app/scripts/Read me first.txt" "Antcloud" "$out"
hdiutil verify -quiet "$out"
echo "Made $out ($(du -h "$out" | cut -f1 | tr -d ' '))"
