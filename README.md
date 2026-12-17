<p align="center">
  <img src="Resources/AppIcon.png" width="96" alt="轻录图标">
</p>

<h1 align="center">轻录</h1>

<p align="center">简单、专注的 Mac 录音工具。</p>

<p align="center">
  <a href="https://github.com/Sinclair2003/light-recorder/releases/latest">下载最新版</a> · macOS 15+ · Apple Silicon
</p>

## 功能

- **自由选择声源**：系统声音、麦克风，或同时录制。
- **灵活控制**：暂停、继续，录制中切换来源和麦克风。
- **录完即用**：保存为一个 M4A 文件，内置列表、播放器和删除功能。
- **转写和回听**　选中录音即可查看转写，按 ⌘F 查找当前录音中的文字。点击段落从对应时间回听。
- **自动截图**　录音前按需打开顶部开关。默认寻找腾讯会议，可在右侧截图设置指定其他窗口。点击关联截图可回听，放大查看时底部播放器仍可用。
- **重点和笔记**　录制或回听时添加时间标记，笔记随录音保存到本机。
- **安心留在本地**：无需账号或额外驱动；关闭窗口后，菜单栏继续录音。

完整安装包包含本地 FunASR 转写环境及模型，解压后即可离线转写。

## 开始使用

1. 在 [发布页面](https://github.com/Sinclair2003/light-recorder/releases) 下载最新版本的两个安装包分卷及 `SHA256SUMS.txt`，放在同一文件夹。
2. 在终端进入该文件夹，运行以下命令校验并合并安装包，然后解压，将「轻录.app」拖入“应用程序”。

   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   cat LightRecorder-v0.6.0.zip.part-aa LightRecorder-v0.6.0.zip.part-ab > LightRecorder-v0.6.0.zip
   unzip LightRecorder-v0.6.0.zip
   ```

3. 打开应用，选择录音来源，按提示授予权限。点击「开始录音」，完成后点击「结束录音」。

录音只保存在本机，可自行选择保存位置。双路录音建议戴耳机；设备切换可能短暂静音，录制时请勿合盖或主动睡眠。

> 当前安装包为本地签名版本，尚未通过 Apple 公证，首次打开可能出现系统安全提示。

## 从源码构建

安装 Apple Command Line Tools 后，在项目目录运行：

```sh
./scripts/install.sh
```

[转写 Beta](docs/TRANSCRIPTION_BETA.md) · [测试与验收](docs/TESTING.md) · [反馈问题](https://github.com/Sinclair2003/light-recorder/issues)

## 转写模型及第三方组件

安装包含 FunASR 本地运行环境，以及 ModelScope 的 Paraformer 语音识别、FSMN VAD、CT-Transformer 标点和 CAM++ 说话人模型。这四个模型的模型卡声明为 Apache License 2.0。各模型卡和 Python 依赖许可文件保留在应用的 `Contents/Resources/FunASREngine` 中。
