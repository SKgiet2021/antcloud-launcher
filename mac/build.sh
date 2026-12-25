#!/bin/bash
# Builds every part of Antcloud for the Mac and packs mac/build/app.noindex/Antcloud.app.
#   ./build.sh          build everything
#   ./build.sh --test   run all tests first, and stop if one fails
# Needs Xcode 26 and: brew install qt go node dotnet@10
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
export DOTNET_ROOT=/opt/homebrew/opt/dotnet@10/libexec
export PATH="/opt/homebrew/opt/dotnet@10/bin:$PATH:/opt/homebrew/bin"
export DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1 NEXT_TELEMETRY_DISABLED=1

if pgrep -f "$root/build/app.noindex/Antcloud.app/Contents" >/dev/null; then
    echo "Antcloud is open. Quit it first: this replaces the app." >&2
    exit 1
fi
step() { printf '\n== %s\n' "$1"; }

[[ -d pages/node_modules ]] || (step "Page tools" && cd pages && npm ci)

if [[ "${1:-}" == "--test" ]]; then
    step "Tests"
    (cd pages && npx tsc --noEmit && npx vitest run)
    (cd engine && dotnet test tests/AntcloudClone.Core.Tests -v q && dotnet test tests/AntcloudClone.Integration.Tests -v q)
    (cd link && go test . -timeout 100s)
    (cd app && swift test)
fi

step "Pages"
(cd pages && npx next build)

step "Engine"
dotnet publish engine/src/AntcloudClone.Host -c Release -r osx-arm64 --self-contained \
    -p:PublishSingleFile=true -p:DebugType=none -o build/engine -v q

step "Link helper"
(cd link && go build -trimpath -tags ts_omit_peerapiserver -ldflags "-s -w" -o ../build/link/antcloud-link .)

step "Stream window"
# Folders ending in .noindex stay out of Spotlight and Launchpad, so only the finished app shows there.
mkdir -p build/stream.noindex
(
    cd build/stream.noindex
    options() { grep -hE '^(DEFINES|CFLAGS|CXXFLAGS|OBJCXXFLAGS) ' app/Makefile.Release 2>/dev/null || true; }
    before="$(options)"
    qmake6 "$root/stream/moonlight-qt.pro" CONFIG+=release QMAKE_APPLE_DEVICE_ARCHS=arm64
    make qmake_all
    # make does not notice changed options, and would mix old parts with new ones.
    [[ "$(options)" == "$before" ]] || make clean
    make -j"$(sysctl -n hw.perflevel0.physicalcpu)" release
)

step "App"
bash app/scripts/bundle.sh
