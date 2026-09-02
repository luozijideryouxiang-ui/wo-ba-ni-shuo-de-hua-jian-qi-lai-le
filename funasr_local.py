#!/usr/bin/env python3
"""Run Fun-ASR Nano locally and write a UTF-8 text transcript."""
from __future__ import annotations

import argparse
import os
import sys
import tempfile
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input")
    parser.add_argument("--output", required=True)
    parser.add_argument("--language", default=None)
    args = parser.parse_args()

    input_file = Path(args.input)
    if not input_file.is_file():
        print(f"找不到输入文件：{input_file}", file=sys.stderr)
        return 2

    allowed_languages = {None, "中文", "英文", "日文"}
    if args.language not in allowed_languages:
        print(f"Fun-ASR Nano 不支持语言提示：{args.language}", file=sys.stderr)
        return 2

    bundled_ffmpeg = Path(__file__).resolve().parent / "ffmpeg"
    result = None
    try:
        with tempfile.TemporaryDirectory(prefix="chinese-transcriber-ffmpeg-") as ffmpeg_shim:
            if bundled_ffmpeg.is_file() and os.access(bundled_ffmpeg, os.X_OK):
                os.environ["PATH"] = f"{bundled_ffmpeg.parent}:{os.environ.get('PATH', '')}"
            else:
                try:
                    import imageio_ffmpeg
                    Path(ffmpeg_shim, "ffmpeg").symlink_to(imageio_ffmpeg.get_ffmpeg_exe())
                    os.environ["PATH"] = f"{ffmpeg_shim}:{os.environ.get('PATH', '')}"
                except (ImportError, OSError) as error:
                    print(f"无法准备 ffmpeg 解码器：{error}", file=sys.stderr)
                    return 1

            try:
                from funasr import AutoModel
            except ImportError:
                print("Fun-ASR Nano 运行环境尚未准备。请在客户端选择 Fun-ASR Nano 后点击“准备运行环境”。", file=sys.stderr)
                return 1

            # CPU is the compatible default on Apple Silicon for the official PyTorch runtime.
            model = AutoModel(
                model=os.environ.get("FUNASR_MODEL_DIR", "FunAudioLLM/Fun-ASR-Nano-2512"),
                vad_model=os.environ.get("FUNASR_VAD_MODEL_DIR", "fsmn-vad"),
                vad_kwargs={"max_single_segment_time": 30000},
                device="cpu",
                disable_update=True,
            )
            generate_kwargs = {"input": [args.input], "cache": {}, "batch_size_s": 60}
            if args.language:
                generate_kwargs["language"] = args.language
            result = model.generate(**generate_kwargs)
    except KeyboardInterrupt:
        print("已手动中断转写。", file=sys.stderr)
        return 130
    except Exception as error:
        print(f"转写失败：{type(error).__name__}: {error}", file=sys.stderr)
        return 1

    if not result:
        print("模型未返回识别结果。", file=sys.stderr)
        return 1
    text = str(result[0].get("text", "")).strip()
    destination = Path(args.output)
    destination.mkdir(parents=True, exist_ok=True)
    output_file = destination / f"{Path(args.input).stem}.txt"
    output_file.write_text(text + "\n", encoding="utf-8")
    print(f"Written: {output_file}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
