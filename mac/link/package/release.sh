#!/bin/bash
# Builds the helper for the PC and fills in both fingerprints: the one of the
# helper in setup.ps1, and the one of setup.ps1 in the app. It uploads nothing.
# Then: commit, put both files of build/helper into the release that setup.ps1
# names, and build the app.
set -euo pipefail
cd "$(dirname "$0")/.."
out="../build/helper"
line="../pages/src/lib/nova/helperInstall.ts"
sum() { shasum -a 256 "$1" | cut -d' ' -f1 | tr a-f A-F; }
# put FILE NAME VALUE: replaces the one quoted value that follows NAME =
put() {
    NAME="$2" VALUE="$3" perl -0pi -e \
        '$n = s/(\Q$ENV{NAME}\E = ["\x27])[^"\x27]*/$1$ENV{VALUE}/g; die "no single $ENV{NAME}\n" if $n != 1' "$1"
}

mkdir -p "$out"
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 \
    go build -trimpath -ldflags "-s -w -H windowsgui" -o "$out/antcloud-link.exe" .
put package/setup.ps1 '$Sha256' "$(sum "$out/antcloud-link.exe")"
put "$line" SETUP_SHA256 "$(sum package/setup.ps1)"
cp package/setup.ps1 "$out/"
echo "Ready in mac/build/helper: antcloud-link.exe and setup.ps1"
