# 我把你说的话捡起来了

> 你只管把 m4a、mp3、视频和会议废话扔进来。它在本地用一只小网兜，把声波里飘着的“话”捞出来，摊平，打成字。

这不是云端录音收集器，也不是要你先学会十个按钮的专业软件：它是一个傻瓜级 Apple Silicon Mac 客户端。拖进去、复制粘贴进来，选一个模型和语言，等它把“呃、那个、然后”从空气里捞回来，最后吐出 TXT、SRT 或 VTT。音频不离开你的 Mac。

它能做的事很具体：

- 拖入、选择，或者直接从访达复制后粘贴音频/视频；临时分享路径失效时会先缓存一份。
- Qwen3-ASR 1.7B、0.6B 和 Fun-ASR Nano 可选；模型缺什么就点“一键安装/修复”。
- 自动、中文、粤语、英语、日语、韩语等语言提示可选；Qwen 支持字幕，Fun-ASR 适合快速出 TXT。
- 进度条会告诉你它跑到哪、每秒写出多少字；同名结果自动避让，不会把旧稿踩扁。

## 使用

1. 双击 `中文语音转写.app`。它的正式项目名叫“我把你说的话捡起来了”，文件名暂时保持简短，免得把 Finder 挤哭。
2. 选择模型，若显示“未安装完整”，点击“一键安装/修复当前模型”。
3. 拖入、选择或粘贴文件，选择语言和导出格式，然后点击“开始转写”。
4. 转写结果默认保存到桌面；同名文件会自动使用 `(2)`、`(3)` 后缀，不覆盖已有结果。

导入文件会先复制到 `~/Library/Application Support/中文语音转写/输入缓存`，避免“语音备忘录”等临时分享路径在模型加载期间失效。进度区每秒更新用时、音频处理倍率和已写入文字的实际字数速度；批处理模型在写出结果前可能暂时显示准备状态。

## 模型、语言和输出

| 模型 | 语言选项 | 输出 |
| --- | --- | --- |
| Qwen3-ASR 1.7B | 自动、中文、粤语、英语、日语、韩语 | TXT、SRT、VTT |
| Qwen3-ASR 0.6B | 自动、中文、粤语、英语、日语、韩语 | TXT、SRT、VTT |
| Fun-ASR Nano | 自动、中文、粤语、英语、日语 | TXT |

粤语在两个后端中作为中文语音的识别提示：Qwen 当前本地 CLI 没有独立粤语代码；Fun-ASR Nano 将粤语作为中文方言处理。字幕输出使用 Qwen ForcedAligner；切换到 Fun-ASR Nano 时界面会自动回到 TXT。

模型命令框仅允许以下白名单命令，不会执行任意 Shell：

```text
help
status
install qwen-1.7
install qwen-0.6
install funasr
```

模型、VAD 和 Python 运行环境安装在 `~/Library/Application Support/中文语音转写`。安装需要联网以及本机 Python 3.10–3.12；完成后可离线转写。应用通过 `imageio-ffmpeg` 自带解码器处理 `.m4a` 等格式，不要求 Homebrew 的 ffmpeg。

## 从源码构建

要求 macOS 13 或更高版本、Apple Silicon、Xcode Command Line Tools，以及 zsh。

```bash
./tests/run_tests.sh
./build_app.sh
./bundle_models.sh /完整路径/Fun-ASR-Nano模型目录  # 可选：内置 Fun-ASR 主模型
```

构建结果位于 `build/中文语音转写.app`。默认使用 ad-hoc 签名；正式分发请设置 `CODESIGN_IDENTITY` 并自行完成 Apple notarization。

## 开源与安全边界

源代码采用 [MIT License](LICENSE)。模型权重和第三方运行依赖遵循各自上游许可证，不提交到 Git 仓库。依赖与模型说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，安全报告方式见 [SECURITY.md](SECURITY.md)，贡献约定见 [CONTRIBUTING.md](CONTRIBUTING.md)。
