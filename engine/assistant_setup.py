"""Native Settings only. No tool, relay or broker request can invoke installation."""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

from assistant_contract import APP_TOOLS, TOOLS, VERSION

# Short labels for desktop Settings, separate from the MCP instructions.
TOOL_DESCRIPTIONS = {
    'analyze_video': 'Generate all three results in order.',
    'cancel_processing': 'Stop the current analysis.',
    'check_local_playback_video': 'Check the attached video and filename.',
    'generate_narration': 'Voice missing or changed descriptions.',
    'check_openai_media_models': 'Check OpenAI video and audio support.',
    'compress_video_for_attachment': 'Prepare a 24 MB or 500 MB video copy.',
    'copy_results': 'Copy results without translating.',
    'extract_audio_segment': 'Get audio from a time range.',
    'extract_video_frames': 'Get still images from a time range.',
    'get_active_project_context': 'Check the project before editing.',
    'get_analysis_context': 'Get context for the next analysis step.',
    'get_audio_descriptions': 'Read saved audio descriptions.',
    'get_connection_status': 'Check the connection to Vidi Studio.',
    'get_description_segment': 'Read one audio description.',
    'get_dialogue_gaps': 'Find pauses between spoken lines.',
    'get_existing_ocr': 'Read saved on-screen text.',
    'get_existing_summary': 'Read the saved summary.',
    'get_frame_at_timestamp': 'Get a frame at a specific time.',
    'get_processing_capabilities': 'Check supported processing options.',
    'get_processing_preferences': 'Read project processing settings.',
    'get_processing_status': 'Check analysis progress.',
    'get_project_details': 'Show project and video details.',
    'get_saved_result': 'Read a specific saved version.',
    'get_scene_boundaries': 'Find where scenes change.',
    'get_transcript': 'Read the saved transcript.',
    'get_transcript_segment': 'Read one transcript segment.',
    'get_video_resource': 'Get access to the local video.',
    'get_video_segment': 'Get a clip from a time range.',
    'list_projects': 'Share the All Projects list.',
    'list_saved_results': 'List saved versions by language.',
    'list_target_languages': 'Show available translation languages.',
    'prepare_video_for_analysis': 'Prepare local media for analysis.',
    'redo_segment_edit': 'Reapply an undone edit.',
    'save_generated_descriptions': 'Save a new audio description version.',
    'save_generated_ocr': 'Save detected on-screen text.',
    'save_generated_summary': 'Save a new summary version.',
    'save_generated_transcript': 'Save a new transcript version.',
    'select_project_language': 'Switch the project language.',
    'select_saved_result': 'Choose the active saved version.',
    'translate_results': 'Save translations in another language.',
    'undo_segment_edit': 'Reverse the last segment edit.',
    'update_description_segments': 'Edit selected audio descriptions.',
    'update_ocr_segments': 'Edit selected on-screen text.',
    'update_transcript_segments': 'Edit selected transcript segments.',
    'validate_description_timing': 'Check audio description timings.',
}

NAME = 'vidi-studio'
MARKET = 'vidi-studio-local'
REGISTRY = '.agents/plugins/marketplace.json'
PACKAGES = '.codex/plugins/vidi-studio-local'
BINARY = 'server/vidistudio-mcp' + ('.exe' if os.name == 'nt' else '')
NEW_CATALOG = dict(name=MARKET, interface=dict(displayName='Vidi Studio Local'), plugins=[])


class SetupError(Exception):
    pass


def location(home, relative):
    """Refuse symlinks, junctions and non-directory parents, including broken links."""
    path = home
    for part in PurePosixPath(relative).parts:
        if part in ('..','/','.') or ':' in part or '\\' in part:
            raise SetupError
        path = path / part
        if path.is_symlink() or (hasattr(path, 'is_junction') and path.is_junction()):
            raise SetupError
    return path


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def catalog(home):
    path = location(home, REGISTRY)
    if not path.exists():
        return path, None, {**NEW_CATALOG, 'plugins':[]}
    if not path.is_file() or path.stat().st_size > 2097152 or path.stat().st_nlink != 1:
        raise SetupError
    raw = path.read_bytes()
    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise SetupError
        return dict(pairs)
    obj = json.loads(raw.decode('utf-8-sig'), object_pairs_hook=unique)
    if not isinstance(obj,dict) or not isinstance(obj.get('name'),str) or not isinstance(obj.get('plugins'),list):
        raise SetupError
    return path, raw, obj


def existing(obj):
    found = [p for p in obj['plugins'] if p.get('name') == NAME]
    if not found:
        return None
    source = found[0].get('source', {})
    path = source.get('path','')
    if (len(found) != 1 or source.get('source') != 'local'
            or not re.fullmatch(r'\./\.codex/plugins/vidi-studio-local/[a-f0-9]{16}-[a-z0-9_-]{8}/vidi-studio',path)):
        raise SetupError
    return path[2:]


def client_copy(home, archive, items):
    # A cached installation is evidence of a copy only, never of active permission.
    root = location(home, '.codex/plugins/cache')
    if not root.is_dir():
        return False
    for path in root.iterdir():
        if not re.fullmatch('[A-Za-z0-9._-]{1,128}',path.name):
            continue
        # ChatGPT documents "local" for local marketplaces. Hosts that honour
        # plugin.json's semantic version use the version string as the cache key.
        for key in (VERSION, 'local'):
            try:
                plugin = location(root, path.name+'/'+NAME+'/'+key+'/plugin.json')
                if plugin.is_file() and plugin.stat().st_size <= 65536:
                    info = json.loads(plugin.read_bytes())
                    if (info.get('name') == NAME and info.get('version') == VERSION
                            and matches(home, plugin.parent.relative_to(home).as_posix(), archive, items, client=True)):
                        return True
            except (OSError, ValueError, AttributeError, SetupError):
                continue
    return False


def contents(archive):
    items = archive.infolist()
    names = {m.filename for m in items}
    if (len(names) != len(items) or len(items)>1000 or sum(m.file_size for m in items)>128*1024*1024
            or not {'plugin.json', 'mcp.json', BINARY}.issubset(names)):
        raise SetupError
    if any(m.is_dir() or stat.S_ISLNK(m.external_attr >> 16) or m.filename.startswith('/')
           or '..' in PurePosixPath(m.filename).parts or '\\' in m.filename or ':' in m.filename for m in items):
        raise SetupError
    manifest = json.loads(archive.read('plugin.json'))
    config = json.loads(archive.read('mcp.json'))['mcpServers']
    if (manifest['name'] != NAME or manifest['version'] != VERSION or list(config) != ['vidistudio']
            or config['vidistudio'] != {'type':'stdio','command':'./'+BINARY,
                                        'args':[],'cwd':'$'+'{PLUGIN_ROOT}'}
            or len([n for n in names if n.startswith('skills/') and n.endswith('/SKILL.md')]) != 9):
        raise SetupError
    return items


def matches(home, relative, archive, items, *, client=False):
    if not relative:
        return False
    # The dual-platform review ZIP has a common launch command and separate notices.
    # Accept that exact variant in a client cache only. Still verify the Windows
    # executable, all skills, branding, manifest and platform-specific notices.
    combined = (client and os.name == 'nt'
                and location(home, relative+'/server/NOTICE-Windows.txt').is_file())
    for item in items:
        filename = 'server/NOTICE-Windows.txt' if combined and item.filename == 'server/NOTICE.txt' else item.filename
        path = location(home, relative+'/'+filename)
        if combined and filename == 'mcp.json':
            expected = archive.read(item).replace(b'./server/vidistudio-mcp.exe"', b'./server/vidistudio-mcp"')
            if not path.is_file() or path.stat().st_size != len(expected) or path.read_bytes() != expected:
                return False
            continue
        if not path.is_file() or path.stat().st_size != item.file_size:
            return False
        if os.name != 'nt' and item.filename == BINARY and not os.access(path,os.X_OK):
            return False
        with archive.open(item) as stream:
            if digest(path) != hashlib.file_digest(stream,'sha256').hexdigest():
                return False
    return True


def install(home, archive, items, fingerprint, path, original, obj, previous):
    # Publish the fully staged directory before a single atomic catalog replacement.
    # Retain any earlier source for clients that still have that copy open.
    root = location(home, PACKAGES)
    root.mkdir(parents=True,mode=0o700,exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=fingerprint[:16]+'-',dir=root))
    relative = (stage/NAME).relative_to(home).as_posix()
    temp = None
    try:
        for item in items:
            target = location(home, relative+'/'+item.filename)
            target.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
            with archive.open(item) as source, target.open('xb') as out:
                shutil.copyfileobj(source,out)
            target.chmod(0o700 if item.external_attr >> 16 & 0o111 else 0o600)
        if not matches(home,relative,archive,items):
            raise SetupError
        if previous:
            next(p for p in obj['plugins'] if p['name']==NAME)['source']['path'] = './'+relative
        else:
            obj['plugins'].append(dict(name=NAME,source=dict(source='local',path='./'+relative),
                category='Creativity',policy=dict(installation='AVAILABLE',authentication='ON_INSTALL')))
        path.parent.mkdir(parents=True,mode=0o700,exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=path.parent,mode='w',encoding='utf-8',delete=False) as f:
            temp = Path(f.name)
            json.dump(obj,f,ensure_ascii=False,indent=2,allow_nan=False)
            f.write('\n')
            f.flush()
            os.fsync(f.fileno())
        if catalog(home)[1] != original:
            raise SetupError
        if original is None:
            os.link(temp,path)  # fail rather than replace a concurrently created catalog
        else:
            os.replace(temp,path)
    except BaseException:
        shutil.rmtree(stage,ignore_errors=True)
        raise
    finally:
        if temp:
            temp.unlink(missing_ok=True)


def inspect(home, payload, add=False):
    result = dict(tools=0, gallery=0, plugin='Check failed', action='', cached=False)
    try:
        import mcp.server.fastmcp  # ensure the native package can actually load the SDK
        for args, output, *_ in TOOLS.values():
            args.model_json_schema()
            output.model_json_schema()
        result.update(tools=len(TOOLS),gallery=len(APP_TOOLS))
        with zipfile.ZipFile(payload) as archive:
            items = contents(archive)
            if archive.testzip():
                raise SetupError
            result['plugin'] = 'Local directory unavailable. See Setup.'
            result['cached'] = client_copy(home, archive, items)
            path, raw, obj = catalog(home)
            previous = existing(obj)
            installed = matches(home,previous,archive,items)
            if not installed and add:
                install(home,archive,items,digest(payload),path,raw,obj,previous)
                installed = True
            if installed:
                result.update(plugin='Installed locally · '+VERSION)
            elif previous:
                result.update(plugin='Update or repair needed',action='Update Local Plugin')
            else:
                result.update(plugin='Local plugin files missing',action='Install Local Plugin')
    except Exception:
        if add:
            result['plugin'] = 'Installation failed. Check the directory and retry.'
        elif result['plugin'] == 'Check failed':
            result['plugin'] = 'Plugin package unavailable. Reinstall Vidi Studio.'
    return result


def desktop_client():
    """Only use the desktop application's bundled CLI, never a PATH lookup."""
    if sys.platform == 'darwin':
        path = Path('/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex')
    elif os.name == 'nt':
        shell = Path(os.environ['SystemRoot'])/'System32/WindowsPowerShell/v1.0/powershell.exe'
        folder = subprocess.check_output([shell, '-NoProfile', '-NonInteractive', '-Command',
            '(Get-AppxPackage -Name OpenAI.Codex).InstallLocation'], timeout=15, text=True).strip()
        if not folder or not Path(folder).is_absolute():
            return None
        path = Path(folder)/'app/resources/codex.exe'
    else:
        return None
    return path if path.is_file() else None


def client_action(home, verb, market):
    if os.environ.get('VIDISTUDIO_SETUP_ISOLATED') or not re.fullmatch('[A-Za-z0-9._-]+', market):
        return False
    try:
        cli = desktop_client()
        if cli:
            subprocess.run([str(cli), 'plugin', verb, NAME+'@'+market], cwd=home, check=True,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=90, env=dict(os.environ, CODEX_HOME=str(home/'.codex')))
            return True
    except (OSError, subprocess.SubprocessError):
        pass
    return False


def remove_local(home, payload, client=False):
    path, raw, obj = catalog(home)
    relative = existing(obj)
    if not relative:
        raise SetupError
    folder = location(home, relative)
    with zipfile.ZipFile(payload) as archive:
        items = contents(archive)
        if not matches(home, relative, archive, items):
            raise SetupError
        expected = {i.filename for i in items}
        if any(p.is_symlink() or getattr(p, 'is_junction', lambda: False)() or
               (not p.is_dir() and p.relative_to(folder).as_posix() not in expected)
               for p in folder.rglob('*')):
            raise SetupError
    if client and not client_action(home, 'remove', obj['name']):
        raise SetupError
    obj['plugins'] = [p for p in obj['plugins'] if p['name'] != NAME]
    with tempfile.NamedTemporaryFile(dir=path.parent, mode='w', encoding='utf-8', delete=False) as stream:
        temp = Path(stream.name)
        json.dump(obj, stream, ensure_ascii=False, indent=2)
    try:
        if catalog(home)[1] != raw:
            raise SetupError
        os.replace(temp, path)
        try:
            for name in expected:
                location(home, relative+'/'+name).unlink()
        except OSError:
            path.write_bytes(raw)
            raise
        for sub in sorted(folder.rglob('*'), reverse=True):
            if sub.is_dir():
                try:
                    sub.rmdir()
                except OSError:
                    pass
        try:
            folder.rmdir()
            folder.parent.rmdir()
        except OSError:
            pass
    finally:
        temp.unlink(missing_ok=True)


def main(add, remove=False):
    folder = Path(sys.executable).resolve().parent.parent
    payload = (folder/'Assets' if os.name == 'nt' else folder)/'VidiStudio-Plugin.zip'
    home = Path.home()
    result = inspect(home, payload, add)
    if remove:
        try:
            remove_local(home, payload, result['cached'])
            result = inspect(home, payload)
        except Exception:
            result['error'] = 'Could not delete the plugin. Close ChatGPT and retry.'
    elif add and result['plugin'].startswith('Installed locally'):
        client_action(home, 'add', catalog(home)[2]['name'])
        result = inspect(home, payload)
    result['tool_descriptions'] = TOOL_DESCRIPTIONS
    result['library_tools'] = sorted(APP_TOOLS)
    result['editor_tools'] = sorted(set(TOOLS) - APP_TOOLS)
    print(json.dumps(result),flush=True)
