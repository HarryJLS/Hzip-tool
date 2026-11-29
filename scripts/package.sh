#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
APP_DIR="$PROJECT_DIR/build/Hzip-tool.app"
if [ ! -d "$APP_DIR" ]; then ./scripts/build.sh; fi
./scripts/verify-app.sh "$APP_DIR"
APP_VERSION="$(python3 scripts/version.py)"
APP_ARCH="$(uname -m)"
case "$APP_ARCH" in
    arm64) ARCH_DESCRIPTION="Apple Silicon（M 系列芯片）" ;;
    x86_64) ARCH_DESCRIPTION="Intel Mac" ;;
    *) echo "Unsupported architecture: $APP_ARCH" >&2; exit 1 ;;
esac
OUTPUT_DIR="$PROJECT_DIR/build/releases"
PACKAGE_NAME="Hzip-tool-${APP_VERSION}-macOS-${APP_ARCH}"
mkdir -p "$OUTPUT_DIR"
STAGE_DIR="$(mktemp -d "$PROJECT_DIR/build/hzip-tool-dmg-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
ditto "$APP_DIR" "$STAGE_DIR/Hzip-tool.app"
ln -snf /Applications "$STAGE_DIR/Applications"
cat >"$STAGE_DIR/安装说明.txt" <<EOF
Hzip-tool $APP_VERSION

将 Hzip-tool.app 拖到 Applications 文件夹，然后打开。
需要 macOS 13 或以上；当前安装包适用于 ${ARCH_DESCRIPTION}。

首次打开：
当前版本使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。
若系统阻止打开，请先尝试启动一次，再到「系统设置 → 隐私与安全性」，
找到 Hzip-tool 的提示，点击「仍要打开」，按系统提示确认。
仅在确认安装包来自 HarryJLS/Hzip-tool 官方 Releases 后进行此操作。
不需要关闭系统 Gatekeeper，也不需要安装 Rust、Python 或 7-Zip。

Finder 右键功能：
打开应用的「权限与右键菜单」，点击「前往访达扩展」。
开启 Hzip-tool，即可在右键菜单中看到蓝绿金色闪电图标。
若需替换原版 FastZip 的紫色菜单，在同一页关闭 FastZip 扩展。
「右键 → 服务」中的 Hzip-tool 操作也可继续使用。

文件权限：
应用无法访问文件时，点击弹窗中的「前往文件访问设置」。
允许所需目录后返回应用，检查访问，再点击「继续原任务」。
只读磁盘请选择其他保存位置。

本地开发版本，使用 ad-hoc 签名，尚未进行 Developer ID 公证。
EOF
hdiutil create -volname "Hzip-tool" -srcfolder "$STAGE_DIR" -format UDZO -ov "$OUTPUT_DIR/$PACKAGE_NAME.dmg"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$OUTPUT_DIR/$PACKAGE_NAME.zip"
(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$PACKAGE_NAME.dmg" "$PACKAGE_NAME.zip" >"SHA256SUMS-${APP_ARCH}.txt"
    shasum -a 256 -c "SHA256SUMS-${APP_ARCH}.txt"
)
hdiutil verify "$OUTPUT_DIR/$PACKAGE_NAME.dmg"
ditto -x -k "$OUTPUT_DIR/$PACKAGE_NAME.zip" "$STAGE_DIR/zip-check"
./scripts/verify-app.sh "$STAGE_DIR/zip-check/Hzip-tool.app"
ls -lh "$OUTPUT_DIR/$PACKAGE_NAME.dmg" "$OUTPUT_DIR/$PACKAGE_NAME.zip"
