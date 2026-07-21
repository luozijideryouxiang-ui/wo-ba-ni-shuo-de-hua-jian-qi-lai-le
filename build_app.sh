#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
BUILD_DIR="$SCRIPT_DIR/build"
APP_DIR="$BUILD_DIR/中文语音转写.app"
STAGING_APP="$BUILD_DIR/.中文语音转写.app.build"
rm -rf "$STAGING_APP"
mkdir -p "$STAGING_APP/Contents/MacOS" "$STAGING_APP/Contents/Resources"

swiftc -O -parse-as-library \
  -file-prefix-map "$SCRIPT_DIR=中文语音转写" \
  -debug-prefix-map "$SCRIPT_DIR=中文语音转写" \
  "$SCRIPT_DIR/ChineseTranscriber.swift" \
  -o "$STAGING_APP/Contents/MacOS/中文语音转写" \
  -framework SwiftUI -framework UniformTypeIdentifiers -framework AVFoundation
cp "$SCRIPT_DIR/Info.plist" "$STAGING_APP/Contents/Info.plist"
cp "$SCRIPT_DIR/transcribe_local.sh" "$STAGING_APP/Contents/Resources/transcribe_local.sh"
cp "$SCRIPT_DIR/funasr_local.py" "$STAGING_APP/Contents/Resources/funasr_local.py"
cp "$SCRIPT_DIR/install_model.sh" "$STAGING_APP/Contents/Resources/install_model.sh"
cp "$SCRIPT_DIR/Assets/AppIcon.icns" "$STAGING_APP/Contents/Resources/AppIcon.icns"
chmod +x "$STAGING_APP/Contents/Resources/transcribe_local.sh" "$STAGING_APP/Contents/Resources/install_model.sh"
if /usr/bin/grep -aFq "$SCRIPT_DIR" "$STAGING_APP/Contents/MacOS/中文语音转写"; then
  echo "构建产物包含本机源码绝对路径。" >&2
  exit 1
fi

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$STAGING_APP"
plutil -lint "$STAGING_APP/Contents/Info.plist"
codesign --verify --deep --strict "$STAGING_APP"
rm -rf "$APP_DIR"
mv "$STAGING_APP" "$APP_DIR"
echo "已生成：$APP_DIR"
