"""Build the desktop payload, a self-contained local marketplace and a directory-review ZIP."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unicodedata
from urllib.parse import urlsplit
import zipfile

from freeze_assistant_plugin import RUNTIME, ROOT, source_stamp

SOURCE = ROOT/'plugins'/'vidi-studio'
OUTPUT = ROOT/'dist'/'connected-assistants'
PLATFORMS = ('macOS','Windows')
MARKET = {'name':'vidi-studio-local', 'interface':{'displayName':'Vidi Studio Local'},
          'plugins':[{'name':'vidi-studio', 'source':{'source':'local','path':'./plugins/vidi-studio'},
                     'policy':{'installation':'AVAILABLE', 'authentication':'ON_INSTALL'}, 'category':'Creativity'}]}


def data(value):
    return (json.dumps(value, ensure_ascii=False, indent=2)+'\n').encode()


def contrast(color, background):
    def luminance(value):
        if not re.fullmatch(r'#[0-9a-fA-F]{6}',value):
            raise ValueError('Use six-digit hex brand colors.')
        rgb = bytes.fromhex(value[1:])
        light = [x/12.92 if x<=0.04045 else ((x+0.055)/1.055)**2.4 for x in (n/255 for n in rgb)]
        return sum(c*w for c,w in zip(light,(0.2126,0.7152,0.0722)))
    a,b = sorted((luminance(color),luminance(background)))
    return (b+0.05)/(a+0.05)


def validate_archive(archive, compressed_size):
    """Check the documented desktop ZIP constraints before replacing a good build.

    https://developers.openai.com/plugins/deploy/submission-errors
    """
    members = archive.infolist()
    if not 0 < compressed_size <= 100_000_000 or not 0 < len(members) <= 5000:
        raise ValueError('Plugin ZIP size or entry count is outside the upload limits.')
    if sum(m.file_size for m in members) > 512 * 1024**2:
        raise ValueError('Extracted plugin exceeds 512 MiB.')
    keys = set()
    for member in members:
        # Windows normalizes backslashes in ZipInfo.filename. Validate the raw
        # spelling too so the decision matches macOS for the same input bytes.
        name = member.orig_filename
        if name != member.filename:
            raise ValueError(f'Unexpected ZIP filename conversion: {name!r}')
        parts = name.split('/')
        key = unicodedata.normalize('NFC',name).casefold()
        if (name != name.strip() or '\\' in name or len(parts)>20
                or any(part in ('', '.', '..') for part in parts)
                or re.match(r'^[a-zA-Z]:',name) or key in keys):
            raise ValueError(f'Nonportable or duplicate plugin filename: {name}')
        if (member.file_size > 100 * 1024**2 or member.flag_bits & 1
                or member.compress_type not in (zipfile.ZIP_DEFLATED, zipfile.ZIP_STORED)
                or not stat.S_ISREG(member.external_attr >> 16)):
            raise ValueError(f'Unsupported plugin file: {name}')
        keys.add(key)
    for key in keys:
        parts = key.split('/')
        if any('/'.join(parts[:i]) in keys for i in range(1,len(parts))):
            raise ValueError(f'Plugin file used as directory: {key}')
    if archive.testzip() is not None:
        raise ValueError('Unreadable plugin ZIP entry.')


def check(source):
    manifest = json.loads((source/'plugin.json').read_bytes())
    assert manifest['name'] == 'vidi-studio' and re.fullmatch(r'\d+\.\d+\.\d+',manifest['version'])
    launch = json.loads((source/'mcp.json').read_bytes())['mcpServers']
    assert launch == {'vidistudio':{'type':'stdio','command':'./server/vidistudio-mcp',
                                    'args':[],'cwd':'$'+'{PLUGIN_ROOT}'}}
    ext = manifest['extensions']['com.openai']
    ui = ext['interface']
    assert not (manifest.get('apps') or ext.get('apps') or (source/'.app.json').exists())
    for key, limit in (('displayName',30), ('shortDescription',30), ('longDescription',4000), ('developerName',80)):
        assert 0 < len(ui[key]) <= limit, key
    assert ui['category'] == 'Creativity'
    for k in ('websiteURL','supportURL','privacyPolicyURL','termsOfServiceURL'):
        url = urlsplit(ui[k])
        assert url.scheme == 'https' and url.hostname and not url.username and not url.password and len(ui[k]) <= 1024, k
    assert contrast(ui['brandColor'],'#ffffff') >= 2 and contrast(ui['brandColorDark'],'#212121') >= 2
    prompts = ui['defaultPrompt']
    normalized = {' '.join(unicodedata.normalize('NFC',p).split()).casefold() for p in prompts}
    assert '' not in normalized and len(normalized) == len(prompts) <= 3
    assert all(0 < len(x) <= 128 and len(x.splitlines())==1 and '@vidistudio' not in x.casefold() for x in prompts)
    for key in ('logo','logoDark','composerIcon','composerIconDark'):
        icon = (source/ui[key]).resolve()
        assert icon.is_relative_to(source.resolve()) and icon.stat().st_size <= 5 * 1024 * 1024
        img = icon.read_bytes()
        assert img[:8] == b'\x89PNG\r\n\x1a\n' and img[16:20] == img[20:24] and int.from_bytes(img[16:20],'big') >= 256
    assert ui['logo'] == ui['composerIcon'] == './assets/vidi-Light.png'
    assert ui['logoDark'] == ui['composerIconDark'] == './assets/vidi-Dark.png'
    assert (source/ui['logo']).read_bytes() != (source/ui['logoDark']).read_bytes()
    assert (source/'assets/server-Transparent.png').read_bytes()[16:24] == (64).to_bytes(4, 'big') * 2
    cases = ext['review']['test_cases']
    assert len(cases['positive']) == 5 and len(cases['negative']) == 3
    for case in cases['positive'] + cases['negative']:
        assert case['prompt'] and case['description']
    assert all(c['tools_triggered'] and c['expected_behavior'] for c in cases['positive'])
    assert ext['review']['commerce'] is False and ext['publication']['countries'] == []
    skills = sorted((source/'skills').glob('*/SKILL.md'))
    assert len(skills) == 9
    analyze = (source/'skills'/'vidi-analyze-video'/'SKILL.md').read_text(encoding='utf-8')
    assert all(t in analyze for t in ('analyze_video', 'analysis_id', 'get_processing_status', 'cancel_processing',
                                      'save_generated_transcript', 'save_generated_summary', 'save_generated_descriptions',
                                      'validate_description_timing', 'chat update', 'analysis.message'))
    for task in ('copy-results','translate-results'):
        guide=(source/'skills'/('vidi-'+task)/'SKILL.md').read_text(encoding='utf-8')
        assert all(word in guide for word in ('list_target_languages','ask_user=true','ask_in_chat','presentation="chat"','next_offset',
                                              'list_saved_results',task.replace('-','_'),'target_language'))
    history=(source/'skills'/'vidi-saved-results'/'SKILL.md').read_text(encoding='utf-8')
    assert all(word in history for word in ('select_saved_result','select_project_language','get_saved_result',
                                              'undo_segment_edit','redo_segment_edit'))
    for path in skills:
        instructions = path.read_text(encoding='utf-8')
        assert all(t in instructions for t in ('saved_languages', 'first available category', 'Auto',
                                              'get_saved_result', 'saved language', 'Markdown', 'Avoid code blocks'))
        assert all(t in instructions for t in ('multiple_projects', 'open_only=true', 'open_project_id', 'Stop and wait',
                                              'check_local_playback_video', 'local_video_name', 'For a check only, stop here.', 'No editor is required.', 'every save or update', 'local_editor_open', 'processing_supported',
                                              'open_only=false', 'library_project_id', 'get_project_details', 'read_supported=true',
                                              'youtube_url', 'youtube_metadata',
                                              'get_transcript', 'get_existing_summary', 'get_audio_descriptions'))
        assert instructions.startswith('---\nname: '+path.parent.name+'\ndescription: ')
    return manifest['version']


def binary(platform, prepare):
    mac = platform == 'macOS'
    target = RUNTIME/('vidistudio-mcp/vidistudio-mcp' if mac else 'vidistudio-mcp.exe')
    stamp = Path(str(target)+'.source')
    def valid():
        return (target.is_file() and stamp.is_file() and stamp.read_text() == source_stamp()
                and Path(str(target)+'.notices.txt').is_file())
    if prepare and not valid():
        if mac != (sys.platform == 'darwin'):
            raise RuntimeError('Build each runtime on its target platform first.')
        args = [sys.executable, str(ROOT/'script/freeze_assistant_plugin.py')]
        if mac:
            identity = os.getenv('VIDISTUDIO_SIGNING_IDENTITY')
            if not identity:
                available = subprocess.check_output(['security','find-identity','-p','codesigning','-v'], text=True)
                choices = re.findall(r'\b([A-F0-9]{40}) "Apple Development:', available)
                if len(choices) != 1:
                    raise RuntimeError('Set VIDISTUDIO_SIGNING_IDENTITY to sign the native plugin.')
                identity = choices[0]
            args.extend(['--identity', identity])
        subprocess.run(args, check=True)
    if not valid():
        raise RuntimeError('Stale or missing plugin runtime. Run the native plugin build first.')
    return target


def entries(platform, target):
    config = json.loads((SOURCE/'mcp.json').read_bytes())
    config['mcpServers']['vidistudio']['command'] = './server/'+target.name
    yield 'mcp.json',data(config),False
    for path in (SOURCE/'plugin.json', SOURCE/'README.md', SOURCE/'assets/vidi-Light.png',
                 SOURCE/'assets/vidi-Dark.png', SOURCE/'assets/server-Transparent.png',
                 *sorted(SOURCE.glob('skills/*/SKILL.md'))):
        yield path.relative_to(SOURCE).as_posix(), path.read_bytes(), False
    yield 'server/'+target.name, target.read_bytes(), True
    yield 'server/NOTICE.txt', Path(str(target)+'.notices.txt').read_bytes(), False
    if platform == 'macOS':
        for path in sorted((target.parent/'_internal').rglob('*')):
            # Keep the top-level interpreter and the versioned framework file. The
            # framework's unversioned alias needs a directory symlink absent from ZIPs.
            if path.is_symlink() and path.name == 'Python' and path.parent.name == 'Python.framework':
                continue
            if path.is_file() and path.name != '.DS_Store':
                assert path.resolve().is_relative_to(target.parent.resolve())
                yield 'server/'+path.relative_to(target.parent).as_posix(), path.read_bytes(), os.access(path,os.X_OK)


def put(archive, name, content, executable=False):
    member = zipfile.ZipInfo(name)
    member.create_system = 3
    member.external_attr = (stat.S_IFREG | (0o755 if executable else 0o644)) << 16
    archive.writestr(member,content,compress_type=zipfile.ZIP_DEFLATED,compresslevel=5)


def package(platform, version, prepare, payload):
    combined = platform == 'Desktop'
    native = 'macOS' if combined else platform
    target = binary(native,prepare)
    windows = binary('Windows',False) if combined else None
    OUTPUT.mkdir(parents=True,exist_ok=True)
    raw = OUTPUT/f'VidiStudio-{version}-{platform}-Plugin.zip'
    local = OUTPUT/f'VidiStudio-{version}-{platform}-Local.zip'
    for path in ([raw] if payload else [raw,local]):
        prefix = '' if path == raw else 'plugins/vidi-studio/'
        with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
            staged = Path(temp)/path.name
            with zipfile.ZipFile(staged,'w') as z:
                if prefix:
                    put(z,'.agents/plugins/marketplace.json',data(MARKET))
                for name, content, executable in entries(native,target):
                    put(z,prefix+name,content,executable)
                if windows:
                    # Desktop resolves the extensionless relative command to .exe on Windows.
                    put(z, prefix+'server/'+windows.name, windows.read_bytes(), True)
                    put(z, prefix+'server/NOTICE-Windows.txt', Path(str(windows)+'.notices.txt').read_bytes())
            with zipfile.ZipFile(staged) as z:
                validate_archive(z, staged.stat().st_size)
                files = z.namelist()
                assert all('..' not in Path(n).parts and not n.startswith('/') and not n.endswith(('.app.json','.env','.key')) for n in files)
                for name in files:
                    if name.endswith('.pem'):
                        assert name == prefix+'server/_internal/certifi/cacert.pem'
                        pem = z.read(name)
                        assert b'BEGIN CERTIFICATE' in pem and b'PRIVATE KEY' not in pem
                assert len([n for n in files if n.endswith('/SKILL.md')]) == 9
                assert z.getinfo(prefix+'server/'+target.name).external_attr >> 16 & 0o111
                if windows:
                    assert z.getinfo(prefix+'server/'+windows.name).external_attr >> 16 & 0o111
                    assert z.read(prefix+'server/NOTICE-Windows.txt')
                    assert z.read(prefix+'server/'+windows.name)[:2] == b'MZ'
                assert json.loads(z.read(prefix+'plugin.json'))['version'] == version
            staged.replace(path)
            if payload:
                # The native app always consumes a stable filename, independent of plugin version.
                dest = ROOT/'build'/'assistant-payload'
                dest.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, staged)
                staged.replace(dest/'VidiStudio-Plugin.zip')
        print(path, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=(*PLATFORMS,'both'),default='macOS' if sys.platform=='darwin' else 'Windows')
    parser.add_argument('--prepare', action='store_true',help='Build the native executable if needed')
    parser.add_argument('--payload',action='store_true',help='Only build the installable payload for the desktop app')
    args = parser.parse_args()
    if args.payload and args.platform == 'both':
        parser.error('Choose one target for the app payload.')
    version = check(SOURCE)
    for platform in PLATFORMS if args.platform=='both' else [args.platform]:
        package(platform,version,args.prepare,args.payload)
    if args.platform == 'both':
        package('Desktop',version,False,False)
