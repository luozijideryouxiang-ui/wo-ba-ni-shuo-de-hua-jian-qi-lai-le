#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_DIR="$SCRIPT_DIR/build/中文语音转写.app"
FUN_MODEL="${1:-${FUN_MODEL_DIR:-}}"
if [[ -z "$FUN_MODEL" ]]; then
  echo "用法：./bundle_models.sh /完整路径/Fun-ASR-Nano模型目录" >&2
  exit 2
fi
if [[ ! -f "$FUN_MODEL/model.pt" ]]; then
  echo "Fun-ASR Nano 模型目录不完整：$FUN_MODEL" >&2
  exit 1
fi
if [[ ! -d "$APP_DIR" ]]; then
  echo "请先运行 ./build_app.sh。" >&2
  exit 1
fi
TARGET="$APP_DIR/Contents/Resources/Models/Fun-ASR-Nano"
mkdir -p "$APP_DIR/Contents/Resources/Models"
rm -rf "$TARGET"
ditto "$FUN_MODEL" "$TARGET"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
echo "已内置 Fun-ASR Nano：$TARGET"
