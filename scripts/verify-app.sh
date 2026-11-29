#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${1:-$PROJECT_DIR/build/Hzip-tool.app}"
EXPECTED_ARCH="${EXPECTED_ARCH:-$(uname -m)}"
EXPECTED_VERSION="$(python3 "$PROJECT_DIR/scripts/version.py")"
EXTENSION_DIR="$APP_DIR/Contents/PlugIns/Hzip Finder.appex"
for BINARY in "$APP_DIR/Contents/MacOS/HzipTool" "$APP_DIR/Contents/MacOS/HzipUpdater" "$APP_DIR/Contents/MacOS/fastzip-core" "$APP_DIR/Contents/MacOS/7zz" "$EXTENSION_DIR/Contents/MacOS/HzipFinder"; do
    test -x "$BINARY"
    lipo "$BINARY" -verify_arch "$EXPECTED_ARCH"
done
for BUNDLE in "$APP_DIR" "$EXTENSION_DIR"; do
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUNDLE/Contents/Info.plist")" = "$EXPECTED_VERSION"
    test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$BUNDLE/Contents/Info.plist")" = "13.0"
done
for RESOURCE in AppIcon.icns Third-Party-Notices.txt 7zip-License.txt 7zip-readme.txt; do
    test -s "$APP_DIR/Contents/Resources/$RESOURCE"
done
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
echo "Verified Hzip-tool $EXPECTED_VERSION ($EXPECTED_ARCH)"
