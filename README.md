<p align="center">
  <img src="Resources/AppIcon.png" width="96" alt="轻录图标">
</p>

<h1 align="center">轻录</h1>

<p align="center">录音、会议截图与离线全文转写。</p>

<p align="center">
  <a href="https://github.com/Sinclair2003/light-recorder/releases/tag/v0.7.0">下载 Mac 版</a> · macOS 15+ · Apple Silicon<br>
  <a href="https://github.com/Sinclair2003/light-recorder/releases/tag/v0.7.0-win">下载 Windows 测试版</a> · Windows 10 2004+ / 11 · x64
</p>

## Windows 测试版

下载 [LightRecorder-win-x64.zip](https://github.com/Sinclair2003/light-recorder/releases/download/v0.7.0-win/LightRecorder-win-x64.zip)，完整解压后运行 `LightRecorder.exe`。需要离线全文转写时，在设置中点击「下载转写环境」（约 2.3 GB），无需手动下载其他压缩包。测试版未签名，尚待 Windows 真机验证，请先用短录音检查声音、截图与转写。

## Mac 版功能

- **自由选择声源**：系统声音、麦克风，或同时录制。
- **灵活控制**：暂停、继续，录制中切换来源和麦克风。
- **录完即用**：保存为一个 M4A 文件，内置列表、播放器和删除功能。
- **转写和回听**　选中录音即可查看转写，按 ⌘F 查找当前录音中的文字。点击段落从对应时间回听。
- **自动截图**　录音前按需打开顶部开关。默认寻找腾讯会议，可在右侧截图设置指定其他窗口。点击关联截图可回听，放大查看时底部播放器仍可用。
- **重点和笔记**　录制或回听时添加时间标记，笔记随录音保存到本机。
- **安心留在本地**：无需账号或额外驱动；关闭窗口后，菜单栏继续录音。

- **后台转写**　结束录音后可自动排队转写和导出，期间可以继续录下一场。所有讲话统一转成全文，不区分说话人。
- **截图重连**　腾讯会议窗口中断后自动寻找可见会议画面，恢复后保存当前画面并关联原录音。可在截图设置中取消重连。
- **保存设置**　自定义保存位置、命名、归档层级和导出方式，也能只对下一次录音生效。

## 在 Mac 上开始使用

1. 在 [发布页面](https://github.com/Sinclair2003/light-recorder/releases/tag/v0.7.0) 下载 `LightRecorder-macOS-arm64.zip` 并解压，将「轻录.app」拖入“应用程序”。
2. 打开应用，选择录音来源，按提示授予权限。点击「开始录音」，完成后点击「结束录音」。
3. 首次使用转写时点击「下载转写模型」。软件会从本项目 GitHub Releases 下载并校验模型和运行环境。下载约需 2.2 GB，安装后的转写可离线运行。已有兼容环境可直接复用。

录音只保存在本机，可自行选择保存位置。双路录音建议戴耳机；设备切换可能短暂静音，录制时请勿合盖或主动睡眠。

> 当前安装包为本地签名版本，尚未通过 Apple 公证，首次打开可能出现系统安全提示。

## 从源码构建

安装 Apple Command Line Tools 后，在项目目录运行：

```sh
./scripts/install.sh
```

[转写 Beta](docs/TRANSCRIPTION_BETA.md) · [测试与验收](docs/TESTING.md) · [反馈问题](https://github.com/Sinclair2003/light-recorder/issues)

## 转写模型及第三方组件

转写环境包含 FunASR 本地运行环境，以及 ModelScope 的 Paraformer 语音识别、FSMN VAD和 CT-Transformer 标点模型。这三个模型的模型卡声明为 Apache License 2.0。各模型卡和 Python 依赖许可文件保留在下载的 `~/Library/Application Support/LightRecorder/Engines/v0.7.0/FunASREngine` 中。
