#!/bin/bash
# Builds Antcloud.app into mac/build/app.noindex. install.sh and share.sh take it from there.
# --allow-missing continues without the engine or stream window, for testing.
# ANTCLOUD_SIGN is the certificate to sign with, for example "Apple Development".
# Without it, a certificate of our own is taken from the keychain that
# scripts/own-signature.sh makes once: then macOS keeps the permissions, like the
# microphone, from build to build. For the sign-in in the Keychain it still asks after
# every build; only a certificate with an Apple team, like "Apple Development", ends that.
set -euo pipefail
# 1 builds the desktop widget; change it to 0 (or run WIDGET=0 ./build.sh) to leave it out.
WIDGET="${WIDGET:-1}"
cd "$(dirname "$0")/.."
allow_missing=0
[[ "${1:-}" == "--allow-missing" ]] && allow_missing=1

identity="${ANTCLOUD_SIGN:-}"
own_keychain="$HOME/Library/Keychains/antcloud-signing.keychain-db"
own_name="Antcloud Local Signing"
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

# Siri, Shortcuts and the widget need the constant values of the intent
# declarations. Compile just those as the same module name as the app, then let
# Xcode's metadata tool put them where the system looks for them.
meta="../build/intents"
rm -rf "$meta" && mkdir -p "$meta"
cat > "$meta/protocols.json" <<'JSON'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]
JSON
find Sources/Antcloud/Intents -name '*.swift' | sort > "$meta/sources.txt"
bin="$(build_app --show-bin-path)"
modules="$bin/Modules"
[[ -d "$modules" ]] || modules="$bin"
xcrun --sdk macosx swiftc -c -O -wmo -parse-as-library -swift-version 6 \
    -module-name Antcloud -target arm64-apple-macos26.0 \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -I "$modules" -file-prefix-map "$PWD=app" \
    -emit-const-values-path "$meta/Antcloud.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$meta/protocols.json" \
    -o "$meta/Antcloud-intents.o" \
    Sources/Antcloud/Intents/PCIntents.swift ||
    { echo "The Siri actions could not be prepared. Check Xcode 26 and the Swift build above." >&2; exit 1; }
printf '%s\n' "$meta/Antcloud.swiftconstvalues" > "$meta/consts.txt"
xcrun appintentsmetadataprocessor --output "$app/Contents/Resources" \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
    --module-name Antcloud \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk 'NR==2{print $3}')" \
    --platform-family macOS \
    --deployment-target 26.0 \
    --target-triple arm64-apple-macos26.0 \
    --source-file-list "$meta/sources.txt" \
    --swift-const-vals-list "$meta/consts.txt" \
    --force
# One layered icon for both apps; Xcode makes every size from it.
icons="$build/icon"
rm -rf "$icons" && mkdir -p "$icons"
xcrun actool Icon/AppIcon.icon --compile "$icons" --app-icon AppIcon --include-all-app-icons \
    --platform macosx --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$icons/partial.plist" --errors --warnings > "$icons/actool.log" ||
    { cat "$icons/actool.log" >&2; exit 1; }
cp "$icons/AppIcon.icns" "$icons/Assets.car" "$app/Contents/Resources/"
# The full licenses go with the app; the page "Licenses" says where they are.
mkdir "$app/Contents/Resources/Licenses"
cp ../stream/LICENSE "$app/Contents/Resources/Licenses/Stream window (GPL 3).txt"
cp ../link/LICENSES.txt "$app/Contents/Resources/Licenses/Private link.txt"
cp LICENSES.txt "$app/Contents/Resources/Licenses/Vega.txt"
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
	<key>CFBundleShortVersionString</key><string>1.2.0</string>
	<key>CFBundleVersion</key><string>3</string>
	<key>NSHumanReadableCopyright</key><string>An independent app for Antcloud cloud PCs, not made by Ant eSports Pvt. Ltd. The stream window is based on Moonlight (GPL 3). See Help &gt; Terms and Legal.</string>
	<key>LSMinimumSystemVersion</key><string>26.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>NSMicrophoneUsageDescription</key><string>Antcloud uses the microphone when you talk on your cloud PC, and when you talk to Vega.</string>
	<key>NSSpeechRecognitionUsageDescription</key><string>Vega turns what you say into text on this Mac.</string>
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

# The widget reads only the summary file the app writes in Application Support.
widget="$app/Contents/PlugIns/AntcloudWidget.appex"
if [[ "$WIDGET" == 1 ]]; then
    mkdir -p "$widget/Contents/MacOS"
    if ! xcrun --sdk macosx swiftc -O -wmo -parse-as-library -module-name AntcloudWidget \
        -target arm64-apple-macos26.0 \
        -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
        -file-prefix-map "$PWD=app" \
        -application-extension \
        -Xlinker -e -Xlinker _NSExtensionMain \
        -o "$widget/Contents/MacOS/AntcloudWidget" \
        Sources/AntcloudWidget/AntcloudWidget.swift Sources/AntcloudWidget/SpaceGame.swift Sources/AntcloudKit/SessionSummary.swift; then
        echo "The widget could not be built. To build without it, run: WIDGET=0 ./build.sh" >&2
        exit 1
    fi
    widget_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
    widget_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
    cat > "$widget/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>Antcloud Widget</string>
	<key>CFBundleDisplayName</key><string>Antcloud</string>
	<key>CFBundleIdentifier</key><string>com.antcloud-clone.app.widget</string>
	<key>CFBundleExecutable</key><string>AntcloudWidget</string>
	<key>CFBundlePackageType</key><string>XPC!</string>
	<key>CFBundleShortVersionString</key><string>$widget_version</string>
	<key>CFBundleVersion</key><string>$widget_build</string>
	<key>LSMinimumSystemVersion</key><string>26.0</string>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
	</dict>
</dict>
</plist>
PLIST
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

if [[ -z "$identity" && -f "$own_keychain" ]]; then
    # codesign only finds a certificate in the list of keychains. Ours is in it for this moment alone.
    lists=()
    while IFS= read -r line; do lists+=("$line"); done < <(security list-keychains -d user | sed -E 's/^ *"//; s/"$//')
    trap 'security list-keychains -d user -s "${lists[@]}"' EXIT
    if security find-generic-password -s "Antcloud signing keychain" -w | { read -r word; security unlock-keychain -p "$word" "$own_keychain"; }; then
        security list-keychains -d user -s "${lists[@]}" "$own_keychain"
        identity="$own_name"
    fi
fi
identity="${identity:--}"

# Inner parts first: signing the app seals what is inside it.
if [[ -d "$widget" ]]; then
    sign --entitlements Signing/widget.entitlements "$widget"
fi
if [[ -d "$window" ]]; then
    sign --deep "$window"
    sign --entitlements Signing/stream.entitlements "$window"
fi
if [[ -d "$app/Contents/Helpers/engine" ]]; then
    [[ -f "$app/Contents/Helpers/engine/link/antcloud-link" ]] &&
        sign --identifier com.antcloud-clone.link "$app/Contents/Helpers/engine/link/antcloud-link"
    [[ -f "$app/Contents/Helpers/engine/antcloud-engine" ]] &&
        sign --identifier com.antcloud-clone.engine --entitlements Signing/engine.entitlements "$app/Contents/Helpers/engine/antcloud-engine"
fi
sign --entitlements Signing/app.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
