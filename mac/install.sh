#!/bin/bash
# Puts the built app into Applications. Other apps are called "AntCloud" too, and
# names there do not tell capital letters apart: never replace one that is not ours.
set -euo pipefail
cd "$(dirname "$0")"
new="build/app.noindex/Antcloud.app"
place="/Applications/Antcloud.app"

[[ -d "$new" ]] || { echo "Build the app first: ./build.sh" >&2; exit 1; }
codesign --verify --deep --strict "$new"
if pgrep -f "/Antcloud( Launcher)?\.app/Contents/MacOS/Antcloud" >/dev/null; then
    echo "Antcloud is open. Quit it first." >&2
    exit 1
fi
if [[ -e "$place" ]]; then
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$place/Contents/Info.plist")"
    [[ "$id" == com.antcloud-clone.app ]] || { echo "$place is another app." >&2; exit 1; }
fi

# Copy first, so a full disk never leaves half an app.
fresh="/Applications/.Antcloud.new.app"
rm -rf "$fresh"
ditto "$new" "$fresh"
rm -rf "$place"
mv "$fresh" "$place"
echo "Installed $place"
