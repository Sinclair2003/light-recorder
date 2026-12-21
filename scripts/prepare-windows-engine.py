"""Build Windows x64 offline transcription assets with uv and Python 3.11+."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile

def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()

def fetch(url, dest, expected):
    if not dest.exists():
        urllib.request.urlretrieve(url, dest)
    if digest(dest) != expected:
        raise ValueError(f'Checksum mismatch: {dest}')

def dependencies(work):
    archive = work / 'crcmod.tar.gz'
    fetch('https://files.pythonhosted.org/packages/6b/b0/e595ce2a2527e169c3bcd6c33d2473c1918e0b7f6826a043ca1245dd4e5b/crcmod-1.7.tar.gz',
          archive, 'dc7051a0db5f2bd48665a990d3ec1cc305a466a77358ca4492826f41f283601e')
    shutil.unpack_archive(archive, work)
    # Select crcmod's built-in pure Python fallback on the build host.
    setup = work / 'crcmod-1.7/setup.py'
    setup.write_text(setup.read_text().split('\ntry:\n    setup(**setup_dict)')[0] +
                     "\ndel setup_dict['ext_modules']\nsetup(**setup_dict)\n")
    target = work / 'site'
    subprocess.run(['uv','pip','install','--target',str(target),'--python-version','3.11',
                    '--python-platform','windows','--no-compile-bytecode','--no-deps',
                    '-r',str(Path(__file__).with_name('windows-engine.txt')),str(setup.parent)],check=True)
    return [target]

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--source-engine', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=Path('dist/windows-engine'))
    parser.add_argument('--site', type=Path, action='append', help='Reuse prebuilt Windows dependencies')
    args = parser.parse_args()
    dest = args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    embed = dest / 'python-embed.zip'
    fetch('https://www.python.org/ftp/python/3.11.9/python-3.11.9-embed-amd64.zip', embed,
          '009d6bf7e3b2ddca3d784fa09f90fe54336d5b60f0e0f305c37f400bf83cfd3b')
    models = args.source_engine / '.cache/modelscope/models'
    vad = models / 'iic--speech_fsmn_vad_zh-cn-16k-common-pytorch/snapshots/master'
    with zipfile.ZipFile(dest/'vad.zip','w',zipfile.ZIP_DEFLATED) as out:
        for name in ['README.md','am.mvn','config.yaml','configuration.json','model.pt']:
            out.write(vad/name,(vad/name).relative_to(models))
    with tempfile.TemporaryDirectory() as temp:
        sites = args.site or dependencies(Path(temp))
        with zipfile.ZipFile(dest/'runtime.zip','w',zipfile.ZIP_DEFLATED,compresslevel=4) as out:
            prefix = 'FunASREngine/python/'
            with zipfile.ZipFile(embed) as py:
                for name in py.namelist():
                    data = py.read(name)
                    if name=='python311._pth':
                        data = b'python311.zip\n.\n../site-packages\nimport site\n'
                    out.writestr(prefix+'python3.11/'+name,data)
            for site in sites:
                for path in sorted(site.rglob('*')):
                    rel = path.relative_to(site)
                    if not path.is_file() or rel.parts[0] in ('bin','Scripts') or path.name in ('direct_url.json','.DS_Store','.lock'):
                        continue
                    if path.suffix in ('.whl','.pyc','.lib','.pdb') or '__pycache__' in rel.parts:
                        continue
                    if path.suffix in ('.so','.dylib') or path.is_symlink():
                        raise ValueError(path)
                    out.write(path,prefix+'site-packages/'+rel.as_posix())
    for name in ['vad.zip','runtime.zip']:
        with zipfile.ZipFile(dest/name) as z:
            if z.testzip() or any('campplus_cn_common.bin' in n for n in z.namelist()):
                raise ValueError(name)
        print(name,digest(dest/name))

if __name__ == '__main__':
    main()
