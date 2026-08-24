#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
TEST_BUILD="$(mktemp -d "${TMPDIR:-/tmp}/chinese-transcriber-tests.XXXXXX")"
trap 'rm -rf "$TEST_BUILD"' EXIT

zsh -n "$PROJECT_DIR/transcribe_local.sh"
zsh -n "$PROJECT_DIR/install_model.sh"
zsh -n "$PROJECT_DIR/build_app.sh"
zsh -n "$PROJECT_DIR/bundle_models.sh"
PYTHONPYCACHEPREFIX="$TEST_BUILD/pycache" python3 -m py_compile "$PROJECT_DIR/funasr_local.py"

USER_PATH_PATTERN='/''Users/[^/]+/'
if grep -RInE "$USER_PATH_PATTERN" "$PROJECT_DIR" \
    --exclude-dir=.git --exclude-dir=build --exclude-dir='中文语音转写.app' \
    --exclude='README*' --exclude='*.md'; then
  echo "检测到硬编码用户路径。" >&2
  exit 1
fi

swiftc -D TESTING -parse-as-library \
  "$PROJECT_DIR/ChineseTranscriber.swift" "$PROJECT_DIR/tests/LanguageTests.swift" \
  -o "$TEST_BUILD/language-tests" \
  -framework SwiftUI -framework UniformTypeIdentifiers -framework AVFoundation
"$TEST_BUILD/language-tests"

echo "全部静态与语言契约测试通过。"
