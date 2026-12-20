#!/bin/bash
# Builds the installer: dist/Mac-File-Explorer-<version>.dmg. Opening it shows
# the app and the Applications folder with an arrow between them; dragging
# the app onto Applications installs it.
#
#   scripts/make-dmg.sh               build the app, then the installer
#   scripts/make-dmg.sh --skip-build  use the app already in dist/
#
# For an installer that opens on other Macs without a security warning, you
# need an Apple Developer ID (not tested here):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"  signs the app and the image
#   NOTARY_PROFILE=<name>  also notarizes and staples it, using credentials saved with
#                          `xcrun notarytool store-credentials <name>`
#
# Needs only the Command Line Tools. It doesn't script Finder, so it shows no
# permission prompts.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="Mac File Explorer"
APP="$ROOT/dist/$APP_NAME.app"
WORK="$ROOT/.build-release/dmg"
VOLUME="/Volumes/$APP_NAME"

if [[ "${1:-}" != "--skip-build" ]]; then
    scripts/build-app.sh
fi
[[ -d "$APP" ]] || { echo "No app at $APP. Run without --skip-build."; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
OUT="$ROOT/dist/Mac-File-Explorer-$VERSION.dmg"

if [[ -e "$VOLUME" ]]; then
    echo "A disk named “$APP_NAME” is mounted. Eject it in Finder, then run this again."
    exit 1
fi

echo "==> Preparing the installer contents"
rm -rf "$WORK"
mkdir -p "$WORK/stage/.background"
cp -R "$APP" "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/stage/.VolumeIcon.icns"
swift scripts/make-dmg-background.swift "$WORK/background.png" "$WORK/background@2x.png"
# One TIFF holding both sizes, so the picture is sharp on Retina screens.
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" \
    -out "$WORK/stage/.background/background.tiff" >/dev/null

echo "==> Making the disk image"
SIZE_MB=$(( $(du -sm "$WORK/stage" | cut -f1) + 20 ))
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$WORK/stage" -fs HFS+ \
    -format UDRW -size "${SIZE_MB}m" -ov "$WORK/writable.dmg"
hdiutil attach -readwrite -noverify -noautoopen -nobrowse -plist "$WORK/writable.dmg" > "$WORK/attach.plist"
MOUNT="$(python3 -I -c 'import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
print(next(e["mount-point"] for e in d["system-entities"] if "mount-point" in e))' "$WORK/attach.plist")"
trap 'hdiutil detach -quiet "$MOUNT" 2>/dev/null || true' EXIT
if [[ "$MOUNT" != "$VOLUME" ]]; then
    echo "The image mounted at $MOUNT, not $VOLUME, so its background wouldn't be found."
    exit 1
fi

# The window: 640 points wide, icons 128 points, the app on the left and
# Applications on the right, matching the arrow in the background. The
# hidden helper files sit far outside the window.
swift scripts/make-dsstore.swift write "$MOUNT" "$MOUNT/.background/background.tiff" 640 428 128 \
    "$APP_NAME.app" 170 180 Applications 470 180 .background 900 900 .VolumeIcon.icns 1000 900
SetFile -a C "$MOUNT"                                   # use .VolumeIcon.icns for the disk
SetFile -a V "$MOUNT/.background" "$MOUNT/.VolumeIcon.icns"
sync
hdiutil detach -quiet "$MOUNT"
trap - EXIT

echo "==> Compressing"
rm -f "$OUT"
hdiutil convert -quiet "$WORK/writable.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT"
rm -f "$WORK/writable.dmg"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "==> Signing the disk image"
    codesign --force --timestamp -s "$SIGN_IDENTITY" "$OUT"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "==> Notarizing (this uploads the image to Apple and waits)"
        xcrun notarytool submit "$OUT" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$OUT"
    fi
fi

echo "==> Done: $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
