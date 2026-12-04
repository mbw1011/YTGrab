#!/bin/bash
# 编译并打包 YTGrab.app
#   ./build.sh            生成 build/YTGrab.app
#   ./build.sh --install  生成后安装到 ~/Applications 并打开
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="YTGrab"

if ! command -v swift >/dev/null 2>&1; then
  echo "❌ 没有找到 Swift 编译器。"
  echo "   请先在终端运行：xcode-select --install"
  echo "   安装完成后再运行一次 ./build.sh"
  exit 1
fi

echo "▶︎ 正在编译（第一次大约需要 1–2 分钟）…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# 本机自签名，避免“已损坏”提示
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "✅ 已生成：$(pwd)/$APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "✅ 已安装到 ~/Applications/$APP_NAME.app"
  open "$HOME/Applications/$APP_NAME.app"
else
  echo "   双击 build/$APP_NAME.app 即可打开，或运行：open \"$APP\""
fi
