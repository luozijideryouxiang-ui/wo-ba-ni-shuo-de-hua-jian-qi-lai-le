# 第三方组件说明

本项目自身源代码使用 MIT License。模型、运行时和解码器仍分别受各自上游许可证约束。

| 组件 | 本版本用途 | 上游与许可证入口 |
| --- | --- | --- |
| Qwen3-ASR 1.7B / 0.6B、Qwen3-ForcedAligner 0.6B | Qwen 识别与字幕时间轴 | [Qwen3-ASR 模型卡（Apache-2.0）](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) |
| Fun-ASR-Nano-2512 | Fun-ASR 本地识别 | [Fun-ASR Nano 模型卡（Apache-2.0）](https://huggingface.co/FunAudioLLM/Fun-ASR-Nano-2512) |
| FunASR 1.3.22 | Fun-ASR 推理工具包 | [FunASR](https://github.com/modelscope/FunASR) |
| mlx-qwen3-asr 0.3.5 | Apple Silicon MLX 推理 | [mlx-qwen3-asr](https://github.com/moona3k/mlx-qwen3-asr) |
| PyTorch / torchaudio | Fun-ASR CPU 推理 | [PyTorch](https://pytorch.org/) |
| imageio-ffmpeg 0.6.0 / FFmpeg | 音视频解码 | [imageio-ffmpeg](https://github.com/imageio/imageio-ffmpeg)、[FFmpeg Legal](https://ffmpeg.org/legal.html) |

模型权重和 Python 依赖不提交进源代码仓库。一键安装器从上述上游服务取得它们；发布包含模型权重的应用前，发布者应再次核对对应模型卡和依赖包内附的许可证文本。
