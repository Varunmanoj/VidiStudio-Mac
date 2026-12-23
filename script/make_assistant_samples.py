"""Generate two self-contained desktop projects for an offline plugin rehearsal on Mac or Windows.

Run on Mac with the installed engine. The local system voice supplies the sample input
only. Neither this script nor an audio synthesis tool ships in the assistant plugin.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ENGINE = Path('/Applications/VidiStudio.app/Contents/Resources/Engine/vidistudio-engine')
ZIP = ROOT/'dist'/'assistant-test-kit'/'VidiStudio-Practice-Projects.zip'
NOTES = """Vidi Studio local plugin practice
=================================

Extract this entire archive to a writable folder. Open only these practice projects for the tests.
Choose File > Open Project Folder and select the folder containing project.json.
Each project has a four-second local MP4 with a synthesized greeting, an imported caption
from 0 to 1 second, a moving color card, two words on screen and a chime.

Start with one editor open. Try this before the editing tests.
“Use Vidi Studio to inspect the local video. What moves, which way does it go, what
words appear and what can you hear? Give timestamps. Tell me which media you
could actually inspect. Do not save yet.” Approve video, audio and frames as needed.
Compare with playback. If the assistant cannot inspect a video, ask it to request
frames at 250, 1250, 2600 and 3375 milliseconds and the four-second audio separately.
If needed, use Prepare Video for ChatGPT and manually attach the local copy.

For one prompt and all three results, use a fresh copy of Blue Practice.
Open Suggested prompts in Connected AI Assistants. Copy Analyze This Video to your
chat. Watch for a new transcript, then a summary using the transcript, then timed
descriptions using both results. You can ask “Which steps have been saved?” in the
same chat. Re-extract the ZIP into another folder before the individual checks.

1. Open Blue Practice. Ask Vidi Studio in a local ChatGPT Desktop thread
   “Read the transcript, show how you would correct Helo to Hello, and keep the timing. Do not save yet.”
   Approve only the requested data. Verify the suggested change and then ask to save a new version.
   The caption should read Hello at 0–1 second. Check the original version under Saved Results.
2. Ask “Translate only the corrected first transcript segment. Ask me which language.”
   Check that the assistant waits for a choice. Say “more” for options 11–20.
   Ask “Search for Hindi.” Check the single matching option, then reply “1”.
   Deny the named copy in Vidi Studio. Verify that nothing changed. Repeat, choose
   Hindi and approve once. Use View Project Language to check the Hindi version.
   The same 0–1 second timing should remain. Return to the original language.
3. Ask “Copy that first segment into Marathi without translating it.” Approve only
   the correct project and language. The text should still be Hello in that copy.
   In the original language ask “Undo the most recent transcript edit.” Check Helo,
   then request a redo. Check Hello and confirm both versions remain accessible.
4. Also open Red Practice in a new editor. Keep both editors open. Ask
   “Using only the saved transcript, save a one-chapter summary in a Vidi Studio project.”
   Approve the list of open projects. Wait for the question about which one to update.
   Reply “Red Practice”. Review the project and requested permissions in Vidi Studio.
   Deny a wrong target. Only approve a save that explicitly names Red Practice.
   Confirm the new summary appears in Red Practice and Blue Practice has no new summary.
5. Ask “Check whether a description at 0.5 to 2 seconds overlaps dialogue. Do not save anything.”
   Choose the intended project when asked. There is a conflict with the first second.
6. Close both editors. Ask for the project list, or deny the request to check cancellation.
   The full list can include your own project names. Only approve it if you want those shared.
7. Turn off local MCP or quit Vidi Studio. Project content should be inaccessible.
   Unzip a fresh copy elsewhere to repeat. No keys or uploads are needed to open these files.

Only the desktop application and these disposable files are local. A connected assistant can
process approved content online. Do not attach media or approve access to unrelated projects.
"""


def main():
    ZIP.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT/'build', prefix='practice-') as folder:
        home = Path(folder).resolve()
        env = {k: v for k, v in os.environ.items() if k in ('PATH', 'LANG', 'TMPDIR', 'USER', 'LOGNAME')}
        env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), VIDISTUDIO_CONFIG=str(home/'test.json'))

        def run(*argv):
            subprocess.run(argv, env=env, check=True, timeout=45, stdout=subprocess.DEVNULL)

        audio = home/'hello.aiff'
        run('/usr/bin/say', '-v', 'Samantha', '-o', audio, 'Hello.')
        output = home/'practice.zip'
        with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('Start here.txt', NOTES)
            for name, color, caption in [('Blue Practice', '0x1565c0', 'Helo'), ('Red Practice', '0xc62828', 'Hello')]:
                video = home/(name+'.mp4')
                word = name.split()[0].upper()
                font = '/System/Library/Fonts/Supplemental/Arial Bold.ttf'
                title = f"drawtext=fontfile='{font}':fontsize=52:fontcolor=white:x=(w-text_w)/2:y=(h-text_h)/2:text="
                filters = (
                    f"[2:v]{title}{word}[card];"
                    "[0:v][card]overlay=x='40+160*(t-1)':y=110:enable='between(t,1,3)',"
                    "drawbox=x=0:y=0:w=iw:h=ih:color=0x152334:t=fill:enable='gte(t,3)',"
                    f"{title}END:enable='gte(t,3)'[v];"
                    "[1:a]atrim=duration=1,apad[hello];"
                    "[3:a]afade=t=out:st=0.04:d=0.36,adelay=3000:all=1[bell];"
                    "[hello][bell]amix=inputs=2:duration=first:normalize=0[a]"
                )
                run(ENGINE.parent/'media'/'ffmpeg', '-nostdin', '-loglevel', 'error',
                    '-f', 'lavfi', '-i', 'color=c=0xf7f7f7:s=640x360:r=24:d=4', '-i', audio,
                    '-f', 'lavfi', '-i', f'color=c={color}:s=240x140:r=24:d=4',
                    '-f', 'lavfi', '-i', 'sine=frequency=880:duration=0.4:sample_rate=48000',
                    '-filter_complex', filters, '-map', '[v]', '-map', '[a]',
                    '-t', '4', '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
                    '-c:a', 'aac', '-ar', '48000', '-movflags', '+faststart', video)
                library = home/name
                run(ENGINE, 'import-video', '--video', video, '--library', library)
                [project_file] = library.glob('*/project.json')
                project = project_file.parent
                text = home/'captions.srt'
                text.write_text(f'1\n00:00:00,000 --> 00:00:01,000\n{caption}\n', encoding='utf-8')
                run(ENGINE, 'import-transcript', '--project', project, '--input', text)
                info = json.loads(project_file.read_bytes())
                assert info['name'] == name and info['duration'] == 4 and info['hasAudio']
                assert info['transcript'][0]['text'] == caption and info['transcript'][0]['end'] == 1
                assert (project/info['source']).is_file()
                probe = project/'metadata'/'probe.json'
                metadata = json.loads(probe.read_bytes())
                metadata['format']['filename'] = info['source']
                probe.write_text(json.dumps(metadata, ensure_ascii=False), encoding='utf-8')
                for path in sorted(project.rglob('*')):
                    if not path.is_file() or path.name.startswith('.') or path.suffix == '.lock':
                        continue
                    assert not path.is_symlink() and path.suffix.lower() in {'.mp4','.jpg','.jpeg','.json','.srt','.png'}
                    contents = path.read_bytes()
                    if path.suffix == '.json':
                        assert not any(key in contents for key in (str(home).encode(),b'/Users/',b'apiKey',b'Bearer '))
                    archive.writestr(name+'/'+path.relative_to(project).as_posix(), contents)
        with zipfile.ZipFile(output) as archive:
            assert archive.testzip() is None
            assert len([f for f in archive.namelist() if f.endswith('/project.json')]) == 2
        output.replace(ZIP)
        print(ZIP, ZIP.stat().st_size)


if __name__ == '__main__':
    main()
