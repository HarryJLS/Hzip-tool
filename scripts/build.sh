#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
APP_DIR="$PROJECT_DIR/build/Hzip-tool.app"
APP_ARCH="$(uname -m)"
case "$APP_ARCH" in arm64|x86_64) ;; *) echo "Unsupported architecture: $APP_ARCH" >&2; exit 1 ;; esac
# Keep Rust/C dependencies compatible with the same minimum macOS as Swift.
export MACOSX_DEPLOYMENT_TARGET=13.0
export APP_VERSION="$(python3 scripts/version.py)"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
if [ ! -x vendor/7zip/7zz ] || ! lipo vendor/7zip/7zz -verify_arch "$APP_ARCH" >/dev/null 2>&1; then
    mkdir -p vendor/7zip
    ENGINE_ARCH=""
    if [ "$APP_ARCH" = "x86_64" ]; then ENGINE_ARCH="-x64"; fi
    curl -fL --retry 2 "https://github.com/ip7z/7zip/releases/download/26.06/7z2606-mac${ENGINE_ARCH}.tar.xz" -o vendor/7zip/7zip.tar.xz
    tar -xf vendor/7zip/7zip.tar.xz -C vendor/7zip
fi
cargo build --release --locked --manifest-path core/Cargo.toml
cp core/target/release/fastzip-core "$APP_DIR/Contents/MacOS/fastzip-core"
cp vendor/7zip/7zz "$APP_DIR/Contents/MacOS/7zz"
cp vendor/7zip/License.txt "$APP_DIR/Contents/Resources/7zip-License.txt"
cp vendor/7zip/readme.txt "$APP_DIR/Contents/Resources/7zip-readme.txt"
python3 scripts/licenses.py "$APP_DIR/Contents/Resources/Third-Party-Notices.txt"
swiftc -O -whole-module-optimization -swift-version 5 -target "${APP_ARCH}-apple-macosx13.0" \
    -framework AppKit -framework Quartz -framework Security -framework FinderSync macos/Sources/*.swift macos/Shared/*.swift \
    -o "$APP_DIR/Contents/MacOS/HzipTool"
python3 scripts/info.py "$APP_DIR/Contents/Info.plist"
swiftc -O -whole-module-optimization -swift-version 5 -target "${APP_ARCH}-apple-macosx13.0" \
    -framework AppKit macos/Shared/UpdateSupport.swift macos/Updater/main.swift \
    -o "$APP_DIR/Contents/MacOS/HzipUpdater"
swiftc -O -swift-version 5 macos/Sources/Support.swift scripts/Icon.swift -framework AppKit -framework Security -o build/icon-generator
build/icon-generator "$PROJECT_DIR/build/AppIcon.iconset"
iconutil -c icns build/AppIcon.iconset -o "$APP_DIR/Contents/Resources/AppIcon.icns"
EXTENSION_DIR="$APP_DIR/Contents/PlugIns/Hzip Finder.appex"
mkdir -p "$EXTENSION_DIR/Contents/MacOS" "$EXTENSION_DIR/Contents/Resources"
swiftc -O -whole-module-optimization -swift-version 5 -target "${APP_ARCH}-apple-macosx13.0" \
    -application-extension -parse-as-library -module-name HzipFinder \
    -framework AppKit -framework FinderSync macos/Shared/FinderRequest.swift macos/FinderExtension/FinderSync.swift \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$EXTENSION_DIR/Contents/MacOS/HzipFinder"
python3 scripts/finder_info.py "$EXTENSION_DIR/Contents/Info.plist"
cp "$APP_DIR/Contents/Resources/AppIcon.icns" "$EXTENSION_DIR/Contents/Resources/AppIcon.icns"
cp build/AppIcon.iconset/icon_16x16@2x.png "$EXTENSION_DIR/Contents/Resources/MenuIcon.png"
codesign --force --sign - --entitlements macos/FinderExtension/Extension.entitlements "$EXTENSION_DIR"
codesign --force --sign - "$APP_DIR/Contents/MacOS/7zz"
codesign --force --sign - "$APP_DIR/Contents/MacOS/fastzip-core"
codesign --force --sign - "$APP_DIR/Contents/MacOS/HzipUpdater"
codesign --force --sign - "$APP_DIR"
./scripts/verify-app.sh "$APP_DIR"
echo "已生成：$APP_DIR"
du -sh "$APP_DIR"
