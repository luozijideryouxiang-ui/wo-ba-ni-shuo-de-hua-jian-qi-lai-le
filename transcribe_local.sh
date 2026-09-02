#!/bin/zsh
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "用法：transcribe_local.sh 输入文件 [--fast] [--language 语言] [--format txt|srt|vtt|json|tsv] [--output 目录]" >&2
  exit 2
fi

CLI="${QWEN_ASR_RUNTIME:-}/bin/mlx-qwen3-asr"
[[ -x "$CLI" ]] || CLI="$(command -v mlx-qwen3-asr || true)"
if [[ -z "$CLI" ]]; then
  echo "未找到 mlx-qwen3-asr。请先安装 Qwen3-ASR 本地运行环境，并确保命令位于 PATH。" >&2
  exit 1
fi
PYTHON="$(dirname "$CLI")/python"
if [[ ! -x "$PYTHON" ]]; then
  echo "Qwen3-ASR Python 运行时不完整。" >&2
  exit 1
fi

FFMPEG_BINARY="$($PYTHON -c 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())')"
SHIM_DIRECTORY="$(mktemp -d "${TMPDIR:-/tmp}/chinese-transcriber.XXXXXX")"
trap 'rm -f "$SHIM_DIRECTORY/ffmpeg"; rmdir "$SHIM_DIRECTORY" 2>/dev/null || true' EXIT
ln -s "$FFMPEG_BINARY" "$SHIM_DIRECTORY/ffmpeg"
export PATH="$SHIM_DIRECTORY:$PATH"

INPUT="$1"; shift
if [[ ! -f "$INPUT" ]]; then
  echo "找不到输入文件：$INPUT" >&2
  exit 2
fi
MODEL="${QWEN_MODEL_17_DIR:-Qwen/Qwen3-ASR-1.7B}"
LANGUAGE="Chinese"
FORMAT="txt"
OUTPUT=""
TIMESTAMPS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fast) MODEL="${QWEN_MODEL_06_DIR:-Qwen/Qwen3-ASR-0.6B}" ;;
    --language) LANGUAGE="$2"; shift ;;
    --auto-language) LANGUAGE="" ;;
    --format) FORMAT="$2"; shift ;;
    --output) OUTPUT="$2"; shift ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
  shift
done
[[ -n "$OUTPUT" ]] || OUTPUT="$(dirname "$INPUT")"
case "$FORMAT" in txt|srt|vtt|json|tsv) ;; *) echo "不支持的格式：$FORMAT" >&2; exit 2 ;; esac
if [[ "$MODEL" != /* ]]; then
  echo "未找到本地 Qwen 模型目录（$MODEL）。请先在客户端点击“一键安装/修复当前模型”。" >&2
  exit 1
fi
if [[ ! -f "$MODEL/config.json" ]]; then
  echo "Qwen 模型目录不完整：$MODEL" >&2
  exit 1
fi
ARGS=("$INPUT" --model "$MODEL" -f "$FORMAT" -o "$OUTPUT")
[[ -n "$LANGUAGE" ]] && ARGS+=(--language "$LANGUAGE")
if [[ "$FORMAT" == "srt" || "$FORMAT" == "vtt" ]]; then
  ARGS+=(--timestamps)
  if [[ -f "${QWEN_ALIGNER_DIR:-}/config.json" ]]; then
    ARGS+=(--forced-aligner "$QWEN_ALIGNER_DIR")
  else
    echo "字幕时间轴模型未安装完整，请点击一键安装/修复当前模型。" >&2
    exit 1
  fi
fi
"$CLI" "${ARGS[@]}"
