#!/bin/bash
# Builds "Mac File Explorer.app" in ./dist, signed with the Hardened Runtime.
#
#   scripts/build-app.sh            build the app
#   scripts/build-app.sh --install  also copy it to ~/Applications
#
# Needs only the Xcode Command Line Tools. It signs ad hoc, which suits this
# Mac. To sign for other Macs, set SIGN_IDENTITY to a Developer ID, such as
# SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)".
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="Mac File Explorer"
BUNDLE_ID="local.mac-file-explorer"
VERSION="1.0"
BUILD="$ROOT/.build-release"
APP="$ROOT/dist/$APP_NAME.app"

echo "==> Building (release)"
swift build -c release --build-path "$BUILD" --product MacFileExplorer
swift build -c release --build-path "$BUILD" --product mfe
BIN="$(swift build -c release --build-path "$BUILD" --show-bin-path)"

echo "==> Making the app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MacFileExplorer" "$APP/Contents/MacOS/MacFileExplorer"
cp "$BIN/mfe" "$APP/Contents/Resources/mfe"

ICONSET="$BUILD/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>MacFileExplorer</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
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
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing with the Hardened Runtime"
# The Hardened Runtime blocks code injection, unsigned libraries and debugger
# attachment. No entitlements loosen it. "-" is an ad hoc signature; a
# Developer ID also gets a secure timestamp, which notarization requires.
IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then TIMESTAMP="--timestamp=none"; else TIMESTAMP="--timestamp"; fi
codesign --force --options runtime "$TIMESTAMP" -s "$IDENTITY" "$APP/Contents/Resources/mfe"
codesign --force --options runtime "$TIMESTAMP" -s "$IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP"
codesign -dv "$APP" 2>&1 | grep -E 'flags|Identifier' || true

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/$APP_NAME.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "==> Installed to ~/Applications/$APP_NAME.app"
fi

echo "==> Done: $APP"
