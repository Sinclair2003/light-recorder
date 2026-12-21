# 本地转写 Beta

轻录使用本地 FunASR 模型将整段录音转为中文全文。首次使用按需下载语音识别、语音活动检测及标点模型，无需下载说话人识别模型。

## 使用

1. 在录音库选择录音，或点击加号导入音频。导入的项目仅在本次打开期间显示。
2. 在中间栏点击「开始转写」。默认在录音正常结束后自动转写并导出文字，纯录音也适用。启动失败会保留「仅下次」设置。导出目录、命名和截图复制/移动方式可在右上角设置中修改。
3. 左侧搜索整个录音库，⌘F 仅搜索当前转写。回车、Shift + 回车分别跳至下一处、上一处。点击命中段落从命中原句回听。缺少时间信息的文字仅供阅读。
4. 录音名称旁的更多菜单提供复制、导出 TXT 和 JSON、重新转写等操作。转写期间不能开始新录音，停止后保留已处理的片段。
5. 新录音按起始时间显示。录音与截图的关联、重点及笔记存放在 `~/Library/Application Support/LightRecorder/Reviews`，按音频路径查找。旧截图可从截图设置中的历史会话查看。移动或重命名音频后原关联不会自动迁移。

首次使用时可从 GitHub 下载本地 Python 运行环境和所需模型。下载完成后，转写进程禁止联网，不上传录音。模型加载和长音频处理需要时间；界面按已完成的片段报告进度。

## 实验功能说明

- 人名、数字、专业术语和音频不清晰的内容需要人工核对。
- 长音频按约十分钟分段。界面将相邻短句紧凑展示，不显示说话人标签。原 JSON 保留时间信息和已有标签。
- 转写结果存放在 `~/Library/Application Support/LightRecorder/Transcriptions`。删除录音不会自动删除其文字。

## 构建

普通源码构建可使用首次运行时下载的环境，也可在右上角设置中选择包含 `.venv` 和本地模型缓存的目录。要把独立运行环境一并打入应用，在准备好兼容的独立运行环境后执行：

```sh
LIGHTRECORDER_FUNASR_ENGINE=/path/to/prepared-engine ./scripts/build.sh
```

如果本机已安装包含转写的轻录，可直接复用安装包中的运行环境：

```sh
LIGHTRECORDER_FUNASR_ENGINE="$HOME/Applications/轻录.app/Contents/Resources/FunASREngine" ./scripts/build.sh
```

模型和 Python 依赖来自各自的上游项目；各模型目录保留了模型卡，Python 依赖的许可文件保留在运行环境中。项目不包含用户录音或转写结果。

开发者可以用一个自行生成的短语音样本记录所需模块，再构建独立环境。以下路径仅示意，`/path/to/python311` 必须是可重定位的 Apple Silicon Python 3.11 发行版；源 FunASR 环境及三个中文模型必须已就绪。

```sh
mkdir -p /tmp/lightrec-audit-job
/path/to/funasr/.venv/bin/python scripts/profile-funasr-engine.py \
  --audio /path/to/synthetic.wav --engine-root /path/to/funasr \
  --job-dir /tmp/lightrec-audit-job --audit /tmp/lightrec-modules.json
python3 scripts/prepare-funasr-engine.py \
  --python-root /path/to/python311 --source-engine /path/to/funasr \
  --module-audit /tmp/lightrec-modules.json --output /tmp/lightrec-engine
LIGHTRECORDER_FUNASR_ENGINE=/tmp/lightrec-engine ./scripts/build.sh
```

打包完成后应在禁止联网且无法读取开发机源环境的条件下重新验证转写，再用于其他机器。
