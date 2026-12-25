#!/bin/bash
# Builds Antcloud.app into mac/build/app.noindex. install.sh and share.sh take it from there.
# --allow-missing continues without the engine or stream window, for testing.
# ANTCLOUD_SIGN is the certificate to sign with, for example "Apple Development".
# Without it the app gets a signature that changes with every build, so macOS
# asks for the Keychain password and the permissions again.
set -euo pipefail
cd "$(dirname "$0")/.."
allow_missing=0
[[ "${1:-}" == "--allow-missing" ]] && allow_missing=1

identity="${ANTCLOUD_SIGN:--}"
build="$(cd .. && pwd)/build"
app="$build/app.noindex/Antcloud.app"
web="../pages/out"
engine="$build/engine"
link="$build/link/antcloud-link"
stream="$build/stream.noindex/app/Antcloud.app"

need() { # path, what it is
    [[ -e "$1" ]] && return 0
    echo "Missing $2: $1" >&2
    [[ $allow_missing == 1 ]] || exit 1
    return 1
}

need "$web/index.html" "the pages (run: npx next build in mac/pages)" || true
# Without the maps the app would carry the name of this Mac's user in its file paths.
build_app() { swift build -c release --product Antcloud -Xswiftc -file-prefix-map -Xswiftc "$PWD=app" "$@"; }
build_app

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp "$(build_app --show-bin-path)/Antcloud" "$app/Contents/MacOS/Antcloud"
strip -S -x "$app/Contents/MacOS/Antcloud" 2>/dev/null
# One layered icon for both apps; Xcode makes every size from it.
icons="$build/icon"
rm -rf "$icons" && mkdir -p "$icons"
xcrun actool Icon/AppIcon.icon --compile "$icons" --app-icon AppIcon --include-all-app-icons \
    --platform macosx --minimum-deployment-target 14.0 \
    --output-partial-info-plist "$icons/partial.plist" --errors --warnings > "$icons/actool.log" ||
    { cat "$icons/actool.log" >&2; exit 1; }
cp "$icons/AppIcon.icns" "$icons/Assets.car" "$app/Contents/Resources/"
# The full licenses go with the app; the page "Licenses" says where they are.
mkdir "$app/Contents/Resources/Licenses"
cp ../stream/LICENSE "$app/Contents/Resources/Licenses/Stream window (GPL 3).txt"
cp ../link/LICENSES.txt "$app/Contents/Resources/Licenses/Private link.txt"
[[ -d "$web" ]] && ditto "$web" "$app/Contents/Resources/web"
if need "$engine/antcloud-engine" "the engine"; then
    ditto "$engine" "$app/Contents/Helpers/engine"
    /usr/bin/python3 scripts/without_brotli.py "$app/Contents/Helpers/engine/antcloud-engine"
fi
need "$link" "the link helper (run: go build in mac/link)" && ditto "$link" "$app/Contents/Helpers/engine/link/antcloud-link"
if need "$stream" "the stream window"; then
    # The build borrows Qt from Homebrew, where any update can break it. Put Qt
    # inside the app instead. That takes a minute, so keep the result until the
    # stream window, its pages or Qt change.
    packed="$build/stream-packed.noindex"
    key="$(cat "$stream/Contents/MacOS/Antcloud" ../stream/app/gui/*.qml "$(command -v macdeployqt)" "$stream/Contents/Info.plist" | shasum -a 256)"
    if [[ "$(cat "$packed/key" 2>/dev/null)" != "$key" ]]; then
        echo "Putting Qt into the stream window..."
        rm -rf "$packed" && mkdir -p "$packed"
        ditto "$stream" "$packed/Antcloud.app"
        macdeployqt "$packed/Antcloud.app" -qmldir=../stream/app/gui -verbose=1
        install_name_tool -delete_rpath /opt/homebrew/lib "$packed/Antcloud.app/Contents/MacOS/Antcloud" 2>/dev/null || true
        codesign --force --deep --sign - "$packed/Antcloud.app" 2>/dev/null
        echo "$key" > "$packed/key"
    fi
    ditto "$packed/Antcloud.app" "$app/Contents/Helpers/Antcloud.app"
fi

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>Antcloud</string>
	<key>CFBundleDisplayName</key><string>Antcloud</string>
	<key>CFBundleIdentifier</key><string>com.antcloud-clone.app</string>
	<key>CFBundleExecutable</key><string>Antcloud</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>NSHumanReadableCopyright</key><string>An independent app for Antcloud cloud PCs, not made by Ant eSports Pvt. Ltd. The stream window is based on Moonlight (GPL 3). See Help &gt; Terms and Legal.</string>
	<key>LSMinimumSystemVersion</key><string>26.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>NSMicrophoneUsageDescription</key><string>Antcloud sends your voice to your cloud PC while the microphone is on.</string>
	<key>NSLocalNetworkUsageDescription</key><string>Antcloud uses the local network to connect to your cloud PC.</string>
</dict>
</plist>
PLIST

window="$app/Contents/Helpers/Antcloud.app"
if [[ -d "$window" ]]; then
    cp "$icons/AppIcon.icns" "$icons/Assets.car" "$window/Contents/Resources/"
    plist="$window/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile AppIcon' "$plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIconName AppIcon' "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$plist"
fi

# The finished app must stand on its own.
borrowed="$(find "$app" -type f \( -name '*.dylib' -o -perm +111 \) -print0 |
    xargs -0 otool -L 2>/dev/null | grep -E '^[[:space:]]+(/opt/|/usr/local/)' || true)"
if [[ -n "$borrowed" ]]; then
    echo "The app still needs files from outside it:" >&2
    sort -u <<<"$borrowed" >&2
    exit 1
fi

# It may go to other people, so it must not say who built it.
if grep -rlaF "/Users/$(id -un)" "$app"; then
    echo "The files above still hold a path from this Mac." >&2
    exit 1
fi

# "runtime" keeps other programs from putting their code into ours, which may
# read the sign-in and hear the microphone. Each part gets only the rights it needs.
sign() { codesign --force --options runtime --sign "$identity" "$@"; }

# Inner parts first: signing the app seals what is inside it.
if [[ -d "$window" ]]; then
    sign --deep "$window"
    sign --entitlements Signing/stream.entitlements "$window"
fi
if [[ -d "$app/Contents/Helpers/engine" ]]; then
    [[ -f "$app/Contents/Helpers/engine/link/antcloud-link" ]] && sign "$app/Contents/Helpers/engine/link/antcloud-link"
    [[ -f "$app/Contents/Helpers/engine/antcloud-engine" ]] &&
        sign --entitlements Signing/engine.entitlements "$app/Contents/Helpers/engine/antcloud-engine"
fi
sign --entitlements Signing/app.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
