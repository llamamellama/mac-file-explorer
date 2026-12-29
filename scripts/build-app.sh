#!/bin/bash
# Builds "Mac File Explorer.app" in ./dist, signed with the Hardened Runtime.
#
#   scripts/build-app.sh            build the app
#   scripts/build-app.sh --install  also copy it to ~/Applications
#
# Needs only the Xcode Command Line Tools. It signs ad hoc, which suits this
# Mac. To sign for other Macs, set SIGN_IDENTITY to your Developer ID, such as
# SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)".
#
# The app is assembled and signed in a staging folder and moves into dist/
# only after its signature checks out, so a failed step never leaves an
# unsigned or half-signed app there.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="Mac File Explorer"
BUNDLE_ID="local.mac-file-explorer"
# The release workflow sets MFE_VERSION from the tag (v1.2 → 1.2).
VERSION="${MFE_VERSION:-1.0}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo "MFE_VERSION must look like 1.2 or 1.2.3, not \"$VERSION\"."
    exit 1
fi
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
BUILD="$ROOT/.build-release"
STAGE="$BUILD/app-stage"
APP_STAGE="$STAGE/$APP_NAME.app"
APP="$ROOT/dist/$APP_NAME.app"
IDENTITY="${SIGN_IDENTITY:--}"

if [[ "$IDENTITY" != "-" && "$IDENTITY" != "Developer ID Application:"* ]]; then
    echo "SIGN_IDENTITY must be a \"Developer ID Application: …\" certificate; other kinds fail notarization."
    exit 1
fi

echo "==> Building (release)"
swift build -c release --build-path "$BUILD" --product MacFileExplorer
BIN="$(swift build -c release --build-path "$BUILD" --show-bin-path)"

echo "==> Making the app bundle"
rm -rf "$STAGE"
mkdir -p "$APP_STAGE/Contents/MacOS" "$APP_STAGE/Contents/Resources"
cp "$BIN/MacFileExplorer" "$APP_STAGE/Contents/MacOS/MacFileExplorer"
# Remove debug symbols and local symbol names, which include build paths
# (and so the builder's user name).
/usr/bin/strip -S -x "$APP_STAGE/Contents/MacOS/MacFileExplorer"

ICONSET="$BUILD/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP_STAGE/Contents/Resources/AppIcon.icns"

# Translations: one .lproj folder per language, checked before they ship.
LANGUAGES=""
for lproj in "$ROOT"/Localization/*.lproj; do
    for f in "$lproj"/*.strings; do /usr/bin/plutil -lint -s "$f" || { echo "Can't read $f"; exit 1; }; done
    cp -R "$lproj" "$APP_STAGE/Contents/Resources/"
    LANGUAGES+="<string>$(basename "$lproj" .lproj)</string>"
done

cat > "$APP_STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array>$LANGUAGES</array>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>MacFileExplorer</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSDesktopFolderUsageDescription</key><string>Mac File Explorer shows and searches the files on your Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Mac File Explorer shows and searches the files in Documents.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Mac File Explorer shows and searches the files in Downloads.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Mac File Explorer shows the files on removable drives.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>Mac File Explorer shows the files on network drives you connect to.</string>
    <key>NSFileProviderDomainUsageDescription</key><string>Mac File Explorer shows and searches the files in cloud folders such as OneDrive and Dropbox.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP_STAGE/Contents/PkgInfo"
# No extended attributes (such as this Mac's provenance mark) in what ships.
/usr/bin/xattr -cr "$APP_STAGE" 2>/dev/null || true

echo "==> Signing with the Hardened Runtime"
# The Hardened Runtime blocks code injection, unsigned libraries and debugger
# attachment. No entitlements loosen it. "-" is an ad hoc signature; a
# Developer ID also gets a secure timestamp, which notarization requires.
if [[ "$IDENTITY" == "-" ]]; then TIMESTAMP="--timestamp=none"; else TIMESTAMP="--timestamp"; fi
/usr/bin/codesign --force --options runtime "$TIMESTAMP" -s "$IDENTITY" "$APP_STAGE"

echo "==> Checking the signature"
/usr/bin/codesign --verify --strict --deep "$APP_STAGE"
DETAILS="$(/usr/bin/codesign -dv "$APP_STAGE" 2>&1)"
if ! grep -q 'flags=.*runtime' <<<"$DETAILS"; then
    echo "The app isn't signed with the Hardened Runtime; not using it."
    exit 1
fi
if [[ "$IDENTITY" != "-" ]] && ! grep -qF "Authority=$IDENTITY" <<<"$DETAILS"; then
    echo "The app wasn't signed by $IDENTITY; not using it."
    exit 1
fi
# (/Users/Shared is on every Mac; the app names it so it's never deleted.)
if strings -a "$APP_STAGE/Contents/MacOS/MacFileExplorer" | grep "/Users/" | grep -qvx "/Users/Shared"; then
    echo "The binary still contains a /Users/ path; not using it."
    exit 1
fi
grep -E 'flags|Identifier=|Authority' <<<"$DETAILS" || true

mkdir -p "$ROOT/dist"
rm -rf "$APP"
mv "$APP_STAGE" "$APP"
rm -rf "$STAGE"

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/$APP_NAME.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "==> Installed to ~/Applications/$APP_NAME.app"
fi

echo "==> Done: $APP (version $VERSION, build $BUILD_NUMBER)"
