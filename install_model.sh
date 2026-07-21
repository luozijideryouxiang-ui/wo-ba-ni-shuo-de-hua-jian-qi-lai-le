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
  exit 1
}

PYTHON_SOURCE="$(select_python)"
case "$ENGINE" in
  qwen-1.7|qwen-0.6) RUNTIME_DIR="$SUPPORT_DIR/Runtimes/qwen" ;;
  funasr) RUNTIME_DIR="$SUPPORT_DIR/Runtimes/funasr" ;;
  *) echo "不支持的模型：$ENGINE" >&2; exit 2 ;;
esac

mkdir -p "$RUNTIME_DIR" "$MODEL_DIR"
[[ -x "$RUNTIME_DIR/bin/python" ]] || "$PYTHON_SOURCE" -m venv "$RUNTIME_DIR"
RUNTIME_PYTHON="$RUNTIME_DIR/bin/python"
"$RUNTIME_PYTHON" -m ensurepip --upgrade
"$RUNTIME_PYTHON" -m pip install --upgrade pip

if [[ "$ENGINE" == qwen-* ]]; then
  "$RUNTIME_PYTHON" -m pip install --upgrade 'mlx-qwen3-asr==0.3.5' imageio-ffmpeg huggingface_hub
  if [[ "$ENGINE" == "qwen-1.7" ]]; then
    MODEL_ID="Qwen/Qwen3-ASR-1.7B"; MODEL_TARGET="$MODEL_DIR/Qwen3-ASR-1.7B"
  else
    MODEL_ID="Qwen/Qwen3-ASR-0.6B"; MODEL_TARGET="$MODEL_DIR/Qwen3-ASR-0.6B"
  fi
  HF_HUB_DISABLE_XET=1 "$RUNTIME_PYTHON" - "$MODEL_ID" "$MODEL_TARGET" "$MODEL_DIR/Qwen3-ForcedAligner-0.6B" <<'PY'
from huggingface_hub import snapshot_download
import sys
snapshot_download(sys.argv[1], local_dir=sys.argv[2])
snapshot_download("Qwen/Qwen3-ForcedAligner-0.6B", local_dir=sys.argv[3])
PY
  "$RUNTIME_PYTHON" - "$MODEL_TARGET" "$MODEL_DIR/Qwen3-ForcedAligner-0.6B" <<'PY'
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
else
  "$RUNTIME_PYTHON" -m pip install --upgrade 'funasr==1.3.22' 'modelscope>=1.38,<2' torch torchaudio imageio-ffmpeg
  FUN_TARGET="$MODEL_DIR/Fun-ASR-Nano"
  if [[ -n "${BUNDLED_FUN_MODEL_DIR:-}" && -f "$BUNDLED_FUN_MODEL_DIR/model.pt" && -f "$BUNDLED_FUN_MODEL_DIR/config.yaml" && -f "$BUNDLED_FUN_MODEL_DIR/multilingual.tiktoken" ]]; then
    echo "检测到应用内置 Fun-ASR Nano，跳过主模型下载。"
    FUN_SOURCE="$BUNDLED_FUN_MODEL_DIR"
  else
    "$RUNTIME_PYTHON" - "$FUN_TARGET" <<'PY'
from modelscope import snapshot_download
import sys
snapshot_download("FunAudioLLM/Fun-ASR-Nano-2512", local_dir=sys.argv[1])
PY
    FUN_SOURCE="$FUN_TARGET"
  fi
  "$RUNTIME_PYTHON" - "$MODEL_DIR/fsmn-vad" <<'PY'
from modelscope import snapshot_download
import sys
snapshot_download("iic/speech_fsmn_vad_zh-cn-16k-common-pytorch", local_dir=sys.argv[1])
PY
  "$RUNTIME_PYTHON" - "$FUN_SOURCE" "$MODEL_DIR/fsmn-vad" <<'PY'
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
fi

echo "$ENGINE 模型与运行环境已安装完成。"
