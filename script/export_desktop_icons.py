"""Export the actual light and dark Mac app icon renditions for MSIX, ICO and plugin assets."""
import json
from pathlib import Path
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT.parent / 'Vidi-Studio-Windows' / 'Vidi Studio Windows' / 'Assets'
ICON = ROOT/'VidiStudio/StudioIcon.icon'
ICO_SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 256]


def ico(assets):
    # ICO containers carry the original target-size PNG resources unchanged.
    offset = 6 + 16 * len(assets)
    header = struct.pack('<HHH', 0, 1, len(assets))
    for size, data in assets.items():
        header += struct.pack('<BBBBHHII', size % 256, size % 256, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
    return header + b''.join(assets.values())


def export():
    root = Path(subprocess.check_output(['xcode-select','-p'], text=True).strip()).parent
    tool = root / 'Applications/Icon Composer.app/Contents/Executables/ictool'
    assert {x['value'] for x in json.loads((ICON/'icon.json').read_text())['fill-specializations']} >= {'system-light','system-dark'}
    plugin = ROOT/'plugins/vidi-studio/assets'
    plugin.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory() as work:
        for theme in ('Light','Dark'):
            renditions = {}
            for size in sorted({*ICO_SIZES, 30, 36, 44, 50, 60, 72, 80, 88, 300, 512}):
                path = Path(work)/f'icon-{theme}-{size}.png'
                subprocess.run([str(tool), str(ICON), '--export-preview','macOS',theme,
                                str(size),str(size),'1',str(path)], check=True, stdout=subprocess.DEVNULL)
                data = path.read_bytes()
                assert struct.unpack('>II',data[16:24]) == (size, size)
                renditions[size] = data
            (plugin/f'vidi-{theme}.png').write_bytes(renditions[512])
            light = theme == 'Light'
            (ASSETS/('AppIcon.ico' if light else 'AppIconDark.ico')).write_bytes(ico({s:renditions[s] for s in ICO_SIZES}))
            for size in [16,20,24,30,32,36,40,44,48,60,64,72,80,96,256]:
                stem = ASSETS/f'Square44x44Logo.targetsize-{size}'
                if light:
                    Path(str(stem)+'.png').write_bytes(renditions[size])
                qualifier = 'lightunplated' if light else 'unplated'
                Path(str(stem)+f'_altform-{qualifier}.png').write_bytes(renditions[size])
            for name,size in [('Square44x44Logo.scale-200',88),('Square150x150Logo.scale-200',300),('StoreLogo',50)]:
                label = name if not light else (name if '.' in name else name+'.scale-100')+'_altform-colorful_theme-light'
                (ASSETS/(label+'.png')).write_bytes(renditions[size])


if __name__ == '__main__':
    export()
