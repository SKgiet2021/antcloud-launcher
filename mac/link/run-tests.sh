#!/bin/sh
# Runs the built tests: Windows over the relay path, Linux (WSL) over the direct path.
cd "$(dirname "$0")/build" || exit 1
(timeout 85 ./link-windows.test.exe -test.v -test.timeout 80s "$@" > win-run.log 2>&1; echo "windows exit $?") &
(LINK_TEST_DIRECT=1 WSLENV=LINK_TEST_DIRECT MSYS_NO_PATHCONV=1 timeout 85 wsl -e "$(wslpath "$PWD" 2>/dev/null || echo /mnt/d/Document/Documents/REA_Antcloud/tools/antcloud-link/build)/link-linux.test" -test.v -test.timeout 80s "$@" > linux-run.log 2>&1; echo "linux exit $?") &
wait
for f in win-run linux-run; do echo "=== $f"; grep -E "^ *(---|FAIL|PASS|panic)|link_test.go" $f.log | grep -v "DERP httpsrv" | cut -c1-190 | tail -50; done
