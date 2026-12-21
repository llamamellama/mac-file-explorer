#!/bin/bash
# Builds the installer: dist/Mac-File-Explorer.dmg. Opening it shows
# the app and the Applications folder with an arrow between them; dragging
# the app onto Applications installs it. A .sha256 file with the installer's
# checksum is written next to it, for people to check their copy.
#
# The file name has no version number, so the README's download link
# (…/releases/latest/download/Mac-File-Explorer.dmg) always gets the newest
# release. The version is in the app and in the release's tag.
#
#   scripts/make-dmg.sh               build the app, then the installer
#   scripts/make-dmg.sh --skip-build  use the app already in dist/
#
# For an installer that opens on other Macs without a security warning, you
# need your own Apple Developer ID (not tested here):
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
VOLUME="/Volumes/$APP_NAME"

if [[ "${1:-}" != "--skip-build" ]]; then
    scripts/build-app.sh
fi

echo "==> Checking the app"
[[ -d "$APP" ]] || { echo "No app at $APP. Run without --skip-build."; exit 1; }
/usr/bin/codesign --verify --strict --deep "$APP"
DETAILS="$(/usr/bin/codesign -dv "$APP" 2>&1)"
grep -q 'flags=.*runtime' <<<"$DETAILS" || { echo "The app isn't signed with the Hardened Runtime."; exit 1; }
if [[ -n "${SIGN_IDENTITY:-}" ]] && ! grep -qF "Authority=$SIGN_IDENTITY" <<<"$DETAILS"; then
    echo "The app in dist/ isn't signed by $SIGN_IDENTITY. Build it again with SIGN_IDENTITY set."
    exit 1
fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
OUT="$ROOT/dist/Mac-File-Explorer.dmg"

if [[ -e "$VOLUME" ]]; then
    echo "A disk named “$APP_NAME” is mounted. Eject it in Finder, then run this again."
    exit 1
fi

# Work in a neutral folder: the window layout records where the image was
# built, and that shouldn't include your user name or project path.
WORK="$(mktemp -d /private/tmp/mfe-dmg.XXXXXX)"
DEV=""
cleanup() {
    [[ -n "$DEV" ]] && /usr/bin/hdiutil detach -quiet "$DEV" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> Preparing the installer contents"
mkdir -p "$WORK/stage/.background"
cp -R "$APP" "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
cp "$APP/Contents/Resources/AppIcon.icns" "$WORK/stage/.VolumeIcon.icns"
# A notarized build opens without a warning, so its window skips those steps.
BG_FLAGS=()
[[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]] && BG_FLAGS=(--notarized)
swift scripts/make-dmg-background.swift "$WORK/background.png" "$WORK/background@2x.png" ${BG_FLAGS[@]+"${BG_FLAGS[@]}"}
# One TIFF holding both sizes, so the picture is sharp on Retina screens.
/usr/bin/tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" \
    -out "$WORK/stage/.background/background.tiff" >/dev/null
/usr/bin/xattr -cr "$WORK/stage" 2>/dev/null || true

echo "==> Making the disk image"
SIZE_MB=$(( $(du -sm "$WORK/stage" | cut -f1) + 20 ))
/usr/bin/hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$WORK/stage" -fs HFS+ \
    -format UDRW -size "${SIZE_MB}m" -ov "$WORK/writable.dmg"
ATTACH="$(/usr/bin/hdiutil attach -readwrite -noverify -noautoopen -nobrowse "$WORK/writable.dmg" 2>/dev/null)"
DEV="$(head -1 <<<"$ATTACH" | cut -f1 | tr -d ' ')"   # the whole disk, for cleanup
MOUNT="$(grep -F "/Volumes/" <<<"$ATTACH" | tail -1 | awk -F '\t' '{print $NF}')"
if [[ "$MOUNT" != "$VOLUME" ]]; then
    echo "The image mounted at “$MOUNT”, not $VOLUME, so its background wouldn't be found."
    exit 1
fi

# The window: 640 points wide, icons 128 points, the app on the left and
# Applications on the right, matching the arrow in the background. The
# hidden helper files sit far outside the window.
swift scripts/make-dsstore.swift write "$MOUNT" "$MOUNT/.background/background.tiff" 640 428 128 \
    "$APP_NAME.app" 170 180 Applications 470 180 .background 900 900 .VolumeIcon.icns 1000 900
if strings -a "$MOUNT/.DS_Store" | grep -qE "/Users/|$(id -un)"; then
    echo "The window layout file contains a personal path; not shipping it."
    exit 1
fi
/usr/bin/SetFile -a C "$MOUNT"                                  # use .VolumeIcon.icns for the disk
/usr/bin/SetFile -a V "$MOUNT/.background" "$MOUNT/.VolumeIcon.icns"
sync
/usr/bin/hdiutil detach -quiet "$DEV"
DEV=""

echo "==> Compressing"
rm -f "$OUT" "$OUT.sha256"
/usr/bin/hdiutil convert -quiet "$WORK/writable.dmg" -format UDZO -imagekey zlib-level=9 -o "$OUT"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "==> Signing the disk image"
    /usr/bin/codesign --force --timestamp -s "$SIGN_IDENTITY" "$OUT"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "==> Notarizing (this uploads the image to Apple and waits)"
        /usr/bin/xcrun notarytool submit "$OUT" --keychain-profile "$NOTARY_PROFILE" --wait \
            --output-format json > "$WORK/notary.json"
        STATUS="$(/usr/bin/plutil -extract status raw -o - "$WORK/notary.json" 2>/dev/null || echo unknown)"
        if [[ "$STATUS" != "Accepted" ]]; then
            ID="$(/usr/bin/plutil -extract id raw -o - "$WORK/notary.json" 2>/dev/null || true)"
            echo "Notarization result: $STATUS."
            [[ -n "$ID" ]] && /usr/bin/xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" || true
            exit 1
        fi
        /usr/bin/xcrun stapler staple "$OUT"
        /usr/bin/xcrun stapler validate "$OUT"
        /usr/sbin/spctl -a -t open --context context:primary-signature -vv "$OUT"
    fi
fi

# A checksum people can compare against, sent to them separately.
SUM="$(/usr/bin/shasum -a 256 "$OUT" | cut -d' ' -f1)"
echo "$SUM  $(basename "$OUT")" > "$OUT.sha256"
echo "==> Done: $OUT, version $VERSION ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
echo "    SHA-256: $SUM"
