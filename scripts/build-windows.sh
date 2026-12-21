#!/bin/zsh
# Windows 版构建/测试脚本（在 macOS 上运行：跨平台构建 + Core 单元测试 + 自包含发布产物）。
# 真实运行需要 Windows 10/11 x64；本脚本产出 zip 后拷到 Windows 解压即可运行。
set -euo pipefail
cd "${0:A:h:h}"

if ! command -v dotnet >/dev/null; then
  printf '%s\n' '未找到 dotnet。请先安装 .NET SDK（brew install --cask dotnet-sdk）。' >&2
  exit 1
fi

windows_root="$PWD/windows"
report_dir="$PWD/artifacts/windows"
mkdir -p "$report_dir"

printf '%s\n' '==> 1/4 运行 Core 单元测试（跨平台，在 macOS 上直接执行）'
dotnet test "$windows_root/LightRecorder.Core.Tests/LightRecorder.Core.Tests.csproj" -c Release --nologo

printf '%s\n' '==> 2/4 编译 WPF 应用（EnableWindowsTargeting 跨平台构建）'
dotnet build "$windows_root/LightRecorder.Windows/LightRecorder.Windows.csproj" -c Release --nologo

printf '%s\n' '==> 3/4 自包含发布（win-x64，无需安装 .NET）'
publish="$windows_root/publish/win-x64"
rm -rf "$publish"
dotnet publish "$windows_root/LightRecorder.Windows/LightRecorder.Windows.csproj" \
  -c Release -r win-x64 --self-contained true \
  -p:DebugType=None -p:DebugSymbols=false -p:PublishSingleFile=false -p:IncludeNativeLibrariesForSelfExtract=true \
  -o "$publish" --nologo

printf '%s\n' '==> 4/4 复制 worker 并打包'
cp windows/resources/TranscribeWorker.py "$publish/TranscribeWorker.py"
dist="$PWD/dist"
mkdir -p "$dist"
archive="$dist/轻录-win-x64.zip"
rm -f "$archive"
# zip 从目录内容打包（不带外层目录、不产生 __MACOSX 资源叉）。
(cd "$publish" && COPYFILE_DISABLE=1 zip -q -r -X "$archive" .)
python3 - "$archive" <<'EOF'
import hashlib, sys
digest = hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest()
print(f'安装包：{sys.argv[1]}')
print(f'sha256：{digest}')
EOF
printf '%s\n' "构建完成：解压 $archive 后运行 LightRecorder.exe。"
