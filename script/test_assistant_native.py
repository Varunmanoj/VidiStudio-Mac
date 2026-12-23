"""Run the actual Mac connection controller with an isolated library and installed engine."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from native_tests import BUILD, prepare, run


if __name__ == '__main__':
    engine = Path(os.getenv('VIDISTUDIO_TEST_ENGINE',
                     '/Applications/VidiStudio.app/Contents/Resources/Engine/vidistudio-engine')).resolve(strict=True)
    if (Path('/private/tmp') / f'vidistudio-{os.getuid()}' / 'assistant-v1.sock').exists():
        raise SystemExit('Turn off the active local connection before running this test.')
    prepare()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix='test-assistant-home-') as work:
        home = Path(work).resolve()
        library = home/'Documents'/'VidiStudio Projects'
        library.mkdir(parents=True)
        os.environ.update(HOME=str(home), CFFIXED_USER_HOME=str(home))
        for key in list(os.environ):
            if key.startswith('VIDISTUDIO_') or key.upper().endswith(('API_KEY', 'TOKEN', 'SECRET')):
                del os.environ[key]
        media = home/'MCP Sample.mp4'
        ffmpeg = engine.parent/'media'/'ffmpeg'
        subprocess.run([str(ffmpeg) if ffmpeg.is_file() else shutil.which('ffmpeg') or 'ffmpeg',
                        '-nostdin', '-loglevel', 'error', '-f', 'lavfi', '-i', 'color=c=blue:s=320x180:r=24',
                        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000', '-t', '4',
                        '-c:v', 'libx264', '-c:a', 'aac', str(media)], check=True, timeout=30)
        subprocess.run([engine, 'import-video', '--library', library, '--video', media],
                       check=True, timeout=30, stdout=subprocess.DEVNULL)
        run('assistant_native.swift', str(engine), str(home))
