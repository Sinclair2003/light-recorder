<p align="center">
  <img src="Resources/AppIcon.png" width="96" alt="轻录图标">
</p>

<h1 align="center">轻录</h1>

<p align="center">简单、专注的 Mac 录音工具。</p>

<p align="center">
  <a href="https://github.com/Sinclair2003/light-recorder/releases/tag/v0.6.1">下载最新版</a> · macOS 15+ · Apple Silicon
</p>

## 功能

- **自由选择声源**：系统声音、麦克风，或同时录制。
- **灵活控制**：暂停、继续，录制中切换来源和麦克风。
- **录完即用**：保存为一个 M4A 文件，内置列表、播放器和删除功能。
- **转写和回听**　选中录音即可查看转写，按 ⌘F 查找当前录音中的文字。点击段落从对应时间回听。
- **自动截图**　录音前按需打开顶部开关。默认寻找腾讯会议，可在右侧截图设置指定其他窗口。点击关联截图可回听，放大查看时底部播放器仍可用。
- **重点和笔记**　录制或回听时添加时间标记，笔记随录音保存到本机。
- **安心留在本地**：无需账号或额外驱动；关闭窗口后，菜单栏继续录音。

转写环境和模型在首次使用时按需下载到本地。

## 开始使用

1. 在 [发布页面](https://github.com/Sinclair2003/light-recorder/releases/tag/v0.6.1) 下载 `LightRecorder-macOS-arm64.zip` 并解压，将「轻录.app」拖入“应用程序”。
2. 打开应用，选择录音来源，按提示授予权限。点击「开始录音」，完成后点击「结束录音」。
3. 首次使用转写时点击「下载转写模型」。软件会从本项目 GitHub Releases 下载并校验模型和运行环境。下载约需 2.2 GB，安装后的转写可离线运行。

录音只保存在本机，可自行选择保存位置。双路录音建议戴耳机；设备切换可能短暂静音，录制时请勿合盖或主动睡眠。

> 当前安装包为本地签名版本，尚未通过 Apple 公证，首次打开可能出现系统安全提示。

## 从源码构建

安装 Apple Command Line Tools 后，在项目目录运行：

```sh
./scripts/install.sh
```

[转写 Beta](docs/TRANSCRIPTION_BETA.md) · [测试与验收](docs/TESTING.md) · [反馈问题](https://github.com/Sinclair2003/light-recorder/issues)

## 转写模型及第三方组件

转写环境包含 FunASR 本地运行环境，以及 ModelScope 的 Paraformer 语音识别、FSMN VAD、CT-Transformer 标点和 CAM++ 说话人模型。这四个模型的模型卡声明为 Apache License 2.0。各模型卡和 Python 依赖许可文件保留在下载的 `~/Library/Application Support/LightRecorder/Engines/v0.6.1/FunASREngine` 中。
