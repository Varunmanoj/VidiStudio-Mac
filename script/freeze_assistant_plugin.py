"""Build the plugin-side stdio server with the locked desktop Python toolchain."""
from pathlib import Path
import argparse
import hashlib
import importlib.metadata as metadata
import os
import subprocess
import sys
import sysconfig

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT/'build'/'plugin-runtime'
SOURCES = ['assistant_stdio.py', 'assistant_contract.py', 'assistant_presence.py', 'assistant_ipc.py']


def source_stamp():
    return hashlib.sha256(b''.join((ROOT/'engine'/name).read_bytes().replace(b'\r\n',b'\n') for name in SOURCES)).hexdigest()


def notices(target):
    from packaging.requirements import Requirement
    from packaging.utils import canonicalize_name
    seen = set()
    names = ['mcp', 'pyinstaller']
    rows = ['Vidi Studio desktop plugin dependencies', 'Python '+sys.version]
    license_file = Path(sysconfig.get_path('stdlib'))/'LICENSE.txt'
    if not license_file.exists():
        license_file = Path(sys.base_prefix)/'LICENSE.txt'
    if license_file.exists():
        rows.append(license_file.read_text(errors='replace'))
    while names:
        name = canonicalize_name(names.pop())
        if name in seen:
            continue
        seen.add(name)
        package = metadata.distribution(name)
        rows.append(f'\n{name} {package.version}')
        for path in package.files or ():
            if ('.dist-info/' in str(path) and path.name.lower().startswith(('license','copying','notice'))):
                rows.append(Path(path.locate()).read_text(encoding='utf-8', errors='replace'))
        for item in package.requires or []:
            req = Requirement(item)
            if not req.marker or req.marker.evaluate({'extra':'crypto' if name == 'pyjwt' else ''}):
                names.append(req.name)
    target.write_text('\n'.join(rows), encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--identity', help='Apple signing identity. Required on macOS.')
    opts = parser.parse_args()
    work = ROOT/'build'/'plugin-freeze'
    work.mkdir(exist_ok=True, parents=True)
    RUNTIME.mkdir(exist_ok=True, parents=True)
    name = 'vidistudio-mcp'
    flags = []
    if sys.platform == 'darwin':
        if not opts.identity:
            parser.error('Provide an Apple signing identity.')
        flags = ['--codesign-identity', opts.identity]
    elif os.name != 'nt':
        parser.error('Use the Windows or Apple Silicon desktop toolchain.')
    # Do not include the app engine, its project code, API clients or user configuration.
    for module in ['assistant_transport','assistant_project','assistant_broker','assistant_media','assistant_analysis',
                   'google','openai','numpy','PIL','pytest','typer','tkinter','yt_dlp','IPython']:
        flags.extend(['--exclude-module',module])
    # Mac sandbox profiles may disallow the semaphore used by one-file unpacking.
    # Ship ready-to-run, signed Mach-O dependencies alongside the launcher there.
    mode = '--onefile' if os.name == 'nt' else '--onedir'
    subprocess.run([sys.executable,'-m','PyInstaller',mode,'--noconfirm','--noupx',
                    '--name',name,'--workpath',str(work),'--specpath',str(work),
                    '--distpath',str(RUNTIME),'--copy-metadata','mcp',*flags,
                    str(ROOT/'engine'/'assistant_stdio.py')],check=True,cwd=ROOT)
    binary = RUNTIME/(name + ('.exe' if os.name == 'nt' else ''))
    if sys.platform == 'darwin':
        binary = binary/name
        subprocess.run(['codesign','--verify','--strict',str(binary)],check=True)
    notices(Path(str(binary)+'.notices.txt'))
    Path(str(binary)+'.source').write_text(source_stamp(), encoding='ascii')
    print(binary, binary.stat().st_size)


if __name__ == '__main__':
    main()
