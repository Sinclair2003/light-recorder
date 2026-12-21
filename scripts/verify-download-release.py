#!/usr/bin/env python3
"""Verify the app and the pinned on-demand engine archives before uploading."""
import argparse
import hashlib
import re
import subprocess
import tempfile
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--app-zip', type=Path, required=True)
parser.add_argument('--assets-dir', type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parent.parent
text = (root / 'Sources/RecorderApp/EngineInstaller.swift').read_text()
assets = dict(re.findall(r'Asset\(file: "([^"]+)", sha256: "([0-9a-f]{64})"', text))
assert set(assets) == {'runtime.zip', 'asr.zip', 'punc.zip'}
for name, expected in assets.items():
    digest = hashlib.sha256()
    with (args.assets_dir / name).open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise SystemExit(f'校验失败: {name}')
    with zipfile.ZipFile(args.assets_dir / name) as archive:
        if any('iic--speech_campplus' in n or n.endswith('campplus_cn_common.bin') for n in archive.namelist()):
            raise SystemExit(f'发现多余的说话人模型: {name}')
        if archive.testzip() is not None:
            raise SystemExit(f'压缩包损坏: {name}')
with tempfile.TemporaryDirectory(prefix='light-recorder-check-') as temp:
    subprocess.run(['/usr/bin/ditto', '-x', '-k', str(args.app_zip), temp], check=True)
    app = Path(temp) / '轻录.app'
    subprocess.run(['codesign', '--verify', '--strict', str(app)], check=True)
    assert (app / 'Contents/Resources/TranscribeWorker.py').read_bytes() == (root / 'Resources/TranscribeWorker.py').read_bytes()
    assert not (app / 'Contents/Resources/FunASREngine').exists()
print('通过：程序签名、转写组件和下载文件的校验值与完整性。')
