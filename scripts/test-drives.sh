#!/bin/bash
# Tests moving files between real kinds of drive (APFS, HFS+, exFAT, FAT32),
# on small disk images made for it and thrown away after. Run it when
# SafeFile or FileCopier changes; scripts/test.sh builds the tests first.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
mounts=()
cleanup() {
    for m in ${mounts[@]+"${mounts[@]}"}; do hdiutil detach -quiet "$m" || hdiutil detach -quiet -force "$m" || true; done
    rm -f "$work"/*.dmg
    rmdir "$work"/* "$work" 2>/dev/null || true
}
trap cleanup EXIT
list=""
for fs in APFS HFS+ ExFAT "MS-DOS FAT32"; do
    name="mfe${fs//[^A-Za-z0-9]/}"
    hdiutil create -quiet -size 64m -fs "$fs" -volname "${name:0:11}" "$work/$name.dmg"
    mkdir "$work/$name"
    hdiutil attach -quiet -nobrowse -mountpoint "$work/$name" "$work/$name.dmg"
    mounts+=("$work/$name")
    list="$list${list:+:}$(cd "$work/$name" && pwd -P)"
done
MFE_TEST_DRIVES="$list" swift test --scratch-path .build/tests --skip-build --filter betweenDrives
