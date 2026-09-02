#!/bin/zsh
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ENGINE="${1:?请指定 qwen-1.7、qwen-0.6 或 funasr}"
SUPPORT_DIR="${ASR_SUPPORT_DIR:?缺少 ASR_SUPPORT_DIR}"
MODEL_DIR="$SUPPORT_DIR/Models"

select_python() {
  local candidate
  for candidate in \
    "$(command -v python3.12 2>/dev/null || true)" \
    "$(command -v python3.11 2>/dev/null || true)" \
    "$(command -v python3.10 2>/dev/null || true)" \
    /Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12 \
    /Library/Frameworks/Python.framework/Versions/3.11/bin/python3.11 \
    /Library/Frameworks/Python.framework/Versions/3.10/bin/python3.10 \
    "$(command -v python3 2>/dev/null || true)"; do
    if [[ -n "$candidate" && -x "$candidate" ]] && "$candidate" -c 'import sys; raise SystemExit(not ((3, 10) <= sys.version_info[:2] < (3, 13)))'; then
      echo "$candidate"; return
    fi
  done
  echo "需要 Python 3.10–3.12 才能安装模型运行时。" >&2
  echo "可执行 brew install python@3.12 安装，或从 https://www.python.org/downloads/macos/ 下载后重试。" >&2
  exit 1
}

PYTHON_SOURCE="$(select_python)"
case "$ENGINE" in
  qwen-1.7|qwen-0.6) RUNTIME_DIR="$SUPPORT_DIR/Runtimes/qwen" ;;
  funasr) RUNTIME_DIR="$SUPPORT_DIR/Runtimes/funasr" ;;
  *) echo "不支持的模型：$ENGINE" >&2; exit 2 ;;
esac

RUNTIME_PYTHON="$RUNTIME_DIR/bin/python"
PIP_FLAGS=(--retries 5 --timeout 60)

validate_qwen_models() {
  "$PYTHON_SOURCE" - "$@" <<'PY'
import json
import sys
from pathlib import Path

required = (
    "config.json", "generation_config.json", "preprocessor_config.json", "tokenizer_config.json",
    "chat_template.json", "merges.txt", "vocab.json",
)

def validate(directory_name):
    directory = Path(directory_name)
    missing = [name for name in required if not (directory / name).is_file() or (directory / name).stat().st_size == 0]
    if missing:
        raise SystemExit(f"模型目录不完整 {directory}: 缺少 {', '.join(missing)}")
    single = directory / "model.safetensors"
    if single.is_file() and single.stat().st_size >= 1_000_000:
        return
    index = directory / "model.safetensors.index.json"
    if not index.is_file():
        raise SystemExit(f"模型目录不完整 {directory}: 缺少权重文件")
    shards = set(json.loads(index.read_text(encoding="utf-8")).get("weight_map", {}).values())
    missing_shards = [name for name in shards if not (directory / name).is_file() or (directory / name).stat().st_size < 1_000_000]
    if not shards or missing_shards:
        raise SystemExit(f"模型目录不完整 {directory}: 权重分片缺失 {', '.join(missing_shards)}")

for path in sys.argv[1:]:
    validate(path)
PY
}

validate_fun_models() {
  "$PYTHON_SOURCE" - "$@" <<'PY'
import sys
from pathlib import Path

main, vad = map(Path, sys.argv[1:])
for path in (main / "config.yaml", main / "multilingual.tiktoken"):
    if not path.is_file() or path.stat().st_size == 0:
        raise SystemExit(f"Fun-ASR Nano 模型不完整：{path}")
if not (main / "model.pt").is_file() or (main / "model.pt").stat().st_size < 100_000_000:
    raise SystemExit("Fun-ASR Nano 权重不完整。")
if not (vad / "config.yaml").is_file() or not (vad / "model.pt").is_file() or (vad / "model.pt").stat().st_size < 100_000:
    raise SystemExit("VAD 模型不完整。")
PY
}

packages_ready() {
  case "$ENGINE" in
    qwen-*) "$RUNTIME_PYTHON" -c 'import mlx_qwen3_asr, huggingface_hub, imageio_ffmpeg' >/dev/null 2>&1 ;;
    funasr) "$RUNTIME_PYTHON" -c 'import funasr, torch, torchaudio, imageio_ffmpeg' >/dev/null 2>&1 ;;
  esac
}

fun_main_model_dir() {
  if [[ -n "${BUNDLED_FUN_MODEL_DIR:-}" && -f "$BUNDLED_FUN_MODEL_DIR/model.pt" && -f "$BUNDLED_FUN_MODEL_DIR/config.yaml" && -f "$BUNDLED_FUN_MODEL_DIR/multilingual.tiktoken" ]]; then
    echo "$BUNDLED_FUN_MODEL_DIR"
  else
    echo "$MODEL_DIR/Fun-ASR-Nano"
  fi
}

models_ready() {
  case "$ENGINE" in
    qwen-1.7) validate_qwen_models "$MODEL_DIR/Qwen3-ASR-1.7B" "$MODEL_DIR/Qwen3-ForcedAligner-0.6B" >/dev/null 2>&1 ;;
    qwen-0.6) validate_qwen_models "$MODEL_DIR/Qwen3-ASR-0.6B" "$MODEL_DIR/Qwen3-ForcedAligner-0.6B" >/dev/null 2>&1 ;;
    funasr) validate_fun_models "$(fun_main_model_dir)" "$MODEL_DIR/fsmn-vad" >/dev/null 2>&1 ;;
  esac
}

if packages_ready && models_ready; then
  echo "$ENGINE 模型与运行环境已就绪，无需重复安装。"
  exit 0
fi

mkdir -p "$RUNTIME_DIR" "$MODEL_DIR"
VENV_CREATED=0
[[ -x "$RUNTIME_PYTHON" ]] || { "$PYTHON_SOURCE" -m venv "$RUNTIME_DIR"; VENV_CREATED=1; }
if [[ $VENV_CREATED -eq 1 ]] || ! "$RUNTIME_PYTHON" -c 'import pip' >/dev/null 2>&1; then
  "$RUNTIME_PYTHON" -m ensurepip --upgrade
fi
PIP_MAJOR="$("$RUNTIME_PYTHON" -m pip --version 2>/dev/null | awk '{print $2}' | cut -d. -f1 || true)"
if [[ ! "$PIP_MAJOR" =~ ^[0-9]+$ ]] || (( PIP_MAJOR < 23 )); then
  "$RUNTIME_PYTHON" -m pip install "${PIP_FLAGS[@]}" --upgrade pip
fi

require_free_space() {
  local required_mb=$1 free_mb
  free_mb="$(df -k "$MODEL_DIR" | awk 'NR==2 {print int($4/1024)}')"
  if [[ ! "$free_mb" =~ ^[0-9]+$ ]] || (( free_mb < required_mb )); then
    echo "目标磁盘剩余空间不足：本次安装约需 ${required_mb}MB，当前仅剩 ${free_mb:-未知}MB，请清理后重试。" >&2
    exit 1
  fi
}

download_failed_hint() {
  echo "模型下载失败：请检查网络连接后重试；已下载的部分支持续传，不会从头开始。" >&2
}

if [[ "$ENGINE" == qwen-* ]]; then
  require_free_space 8500
  if ! packages_ready; then
    "$RUNTIME_PYTHON" -m pip install "${PIP_FLAGS[@]}" --upgrade 'mlx-qwen3-asr==0.3.5' 'huggingface_hub==1.24.0' 'imageio-ffmpeg==0.6.0'
  fi
  if [[ "$ENGINE" == "qwen-1.7" ]]; then
    MODEL_ID="Qwen/Qwen3-ASR-1.7B"; MODEL_REVISION="7278e1e70fe206f11671096ffdd38061171dd6e5"; MODEL_TARGET="$MODEL_DIR/Qwen3-ASR-1.7B"
  else
    MODEL_ID="Qwen/Qwen3-ASR-0.6B"; MODEL_REVISION="5eb144179a02acc5e5ba31e748d22b0cf3e303b0"; MODEL_TARGET="$MODEL_DIR/Qwen3-ASR-0.6B"
  fi
  ALIGNER_ID="Qwen/Qwen3-ForcedAligner-0.6B"; ALIGNER_REVISION="c7cbfc2048c462b0d63a45797104fc9db3ad62b7"; ALIGNER_TARGET="$MODEL_DIR/Qwen3-ForcedAligner-0.6B"
  if ! HF_HUB_DISABLE_XET=1 "$RUNTIME_PYTHON" - \
      "$MODEL_ID" "$MODEL_REVISION" "$MODEL_TARGET" "$ALIGNER_ID" "$ALIGNER_REVISION" "$ALIGNER_TARGET" <<'PY'
from huggingface_hub import snapshot_download
import sys
import time

def fetch(repo_id, revision, local_dir):
    try:
        snapshot_download(repo_id, revision=revision, local_dir=local_dir)
    except Exception:
        print("下载中断，正在重试（第 2/2 次）……已下载的部分支持续传。", file=sys.stderr)
        time.sleep(2)
        snapshot_download(repo_id, revision=revision, local_dir=local_dir)

main_id, main_rev, main_dir, aligner_id, aligner_rev, aligner_dir = sys.argv[1:7]
fetch(main_id, main_rev, main_dir)
fetch(aligner_id, aligner_rev, aligner_dir)
PY
  then
    download_failed_hint
    exit 1
  fi
  validate_qwen_models "$MODEL_TARGET" "$ALIGNER_TARGET"
else
  require_free_space 6000
  if ! packages_ready; then
    "$RUNTIME_PYTHON" -m pip install "${PIP_FLAGS[@]}" --upgrade 'funasr==1.3.22' 'modelscope>=1.38,<2' 'torch==2.13.0' 'torchaudio==2.11.0' 'imageio-ffmpeg==0.6.0'
  fi
  FUN_TARGET="$MODEL_DIR/Fun-ASR-Nano"
  FUN_SOURCE="$(fun_main_model_dir)"
  if [[ -n "${BUNDLED_FUN_MODEL_DIR:-}" && "$FUN_SOURCE" == "$BUNDLED_FUN_MODEL_DIR" ]]; then
    echo "检测到应用内置 Fun-ASR Nano，跳过主模型下载。"
  else
    if ! "$RUNTIME_PYTHON" - "$FUN_TARGET" <<'PY'
from modelscope import snapshot_download
import sys
import time

try:
    snapshot_download("FunAudioLLM/Fun-ASR-Nano-2512", local_dir=sys.argv[1])
except Exception:
    print("下载中断，正在重试（第 2/2 次）……已下载的部分支持续传。", file=sys.stderr)
    time.sleep(2)
    snapshot_download("FunAudioLLM/Fun-ASR-Nano-2512", local_dir=sys.argv[1])
PY
    then
      download_failed_hint
      exit 1
    fi
  fi
  if ! "$RUNTIME_PYTHON" - "$MODEL_DIR/fsmn-vad" <<'PY'
from modelscope import snapshot_download
import sys
import time

try:
    snapshot_download("iic/speech_fsmn_vad_zh-cn-16k-common-pytorch", local_dir=sys.argv[1])
except Exception:
    print("下载中断，正在重试（第 2/2 次）……已下载的部分支持续传。", file=sys.stderr)
    time.sleep(2)
    snapshot_download("iic/speech_fsmn_vad_zh-cn-16k-common-pytorch", local_dir=sys.argv[1])
PY
  then
    download_failed_hint
    exit 1
  fi
  validate_fun_models "$FUN_SOURCE" "$MODEL_DIR/fsmn-vad"
fi

echo "$ENGINE 模型与运行环境已安装完成。"
