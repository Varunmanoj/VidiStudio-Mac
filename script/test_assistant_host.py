"""Verify a trusted local Vidi Studio build in an isolated Codex host. Practice uses a temporary thread. No model turns."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

NAME = 'vidi-studio'
DEFAULT_ID = NAME + '@vidi-studio-local'
SKILLS = {'vidi-saved-results','vidi-copy-results','vidi-translate-results','vidi-analyze-video','vidi-projects','vidi-transcription','vidi-descriptions','vidi-summary','vidi-screen-text'}


def unpack(archive, root):
    with zipfile.ZipFile(archive) as payload:
        assert not payload.testzip()
        for member in payload.infolist():
            path = PurePosixPath(member.filename)
            assert (not path.is_absolute() and '..' not in path.parts and ':' not in member.filename
                    and chr(92) not in member.filename and not stat.S_ISLNK(member.external_attr >> 16))
            dest = Path(payload.extract(member, root))
            if not member.is_dir():
                dest.chmod(0o700 if member.external_attr >> 16 & 0o111 else 0o600)


@contextmanager
def desktop_presence(home):
    """Simulate GUI lifecycle only. Never approve a request or supply a project path."""
    if os.name == 'nt':
        import win32api
        import win32event
        event = win32event.CreateEvent(None, True, True, r'Local\VidiStudio-Desktop-Running-v1')
        if win32api.GetLastError() == 183:
            event.Close()
            raise RuntimeError('Close Vidi Studio before running the Windows lifecycle fixture.')
        close = event.Close
    elif sys.platform == 'darwin':
        import fcntl
        marker = home/'Library/Application Support/VidiStudio/desktop.lock'
        marker.parent.mkdir(parents=True, exist_ok=True)
        lock = marker.open('xb')
        fcntl.flock(lock, fcntl.LOCK_EX)
        close = lock.close
    else:
        raise RuntimeError('This check needs macOS or Windows.')
    try:
        yield
    finally:
        close()


@contextmanager
def desktop_fixture(home, engine, env):
    with desktop_presence(home):
        with subprocess.Popen([engine, 'assistant-broker', '1.0.test'], cwd=home, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, encoding='utf-8') as process:
            try:
                assert json.loads(process.stdout.readline())['event'] == 'ready'
                def editor(opened, local=True):
                    command = dict(command='editor', open='yes' if opened else 'no',
                                   has_local=opened and local, active_local=opened and local)
                    process.stdin.write(json.dumps(command)+'\n')
                    process.stdin.flush()
                yield editor
            finally:
                process.stdin.close()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.terminate()


def lifecycle(home, engine, env, rpc):
    """Poll the same app-server instance, including the original closed state."""
    from itertools import count
    requests = count(10)
    def expect(number):
        deadline = time.monotonic()+17
        while True:
            servers = rpc('mcpServerStatus/list', {}, next(requests))['data']
            server, = [s for s in servers if s['name'] == 'vidistudio']
            actual = len(server['tools'])
            if not server.get('toolsError') and actual == number:
                if number == 16:
                    assert set(server['tools']) == {
                        'get_connection_status', 'get_processing_capabilities', 'list_projects', 'get_project_details',
                        'get_processing_preferences', 'list_saved_results', 'get_saved_result', 'list_target_languages',
                        'get_transcript', 'get_transcript_segment', 'get_existing_summary', 'get_audio_descriptions',
                        'get_description_segment', 'get_existing_ocr', 'get_dialogue_gaps', 'validate_description_timing'}
                print('Host reports', actual, 'tools.', flush=True)
                return
            if time.monotonic() >= deadline:
                raise AssertionError(f'Expected {number} tools, host reported {actual}.')
            time.sleep(1)
    with desktop_fixture(home, engine, env) as editor:
        editor(False)
        expect(16)
        editor(True)
        expect(41)
        editor(True, local=False)
        expect(16)
        editor(True)
        expect(41)
        editor(False)
        expect(16)
    expect(0)
    print('PASS: host discovery with simulated gallery, local and YouTube editors and app close. No project opened.')


def practice(home, engine, archive, rpc):
    """Use the real local host's thread tools without starting a model turn."""
    import asyncio
    from contextlib import asynccontextmanager
    from itertools import count
    from mcp import types
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from script.test_assistant_samples import exercise
    fixture = home/'Practice'
    if not archive.is_file() or archive.stat().st_size > 4000000:
        raise ValueError('Use the trusted practice kit generated by make_assistant_samples.py.')
    with zipfile.ZipFile(archive) as z:
        if sum(e.file_size for e in z.infolist()) > 4000000:
            raise ValueError('Unexpected practice kit size.')
    unpack(archive,fixture)
    counter = count(50)

    @asynccontextmanager
    async def connect():
        thread = rpc('thread/start',dict(cwd=str(home),ephemeral=True),next(counter))['thread']['id']
        target = dict(server='vidistudio',threadId=thread)

        class LocalSession:
            async def call_tool(self,name,arguments,progress_callback=None):
                result = rpc('mcpServer/tool/call',dict(**target,tool=name,arguments=arguments),next(counter))
                if result.get('isError') is None:
                    result['isError'] = False
                return types.CallToolResult.model_validate(result)

            async def read_resource(self,uri):
                raw = rpc('mcpServer/resource/read',dict(**target,uri=uri),next(counter))
                return types.ReadResourceResult.model_validate(raw)

        yield LocalSession()

    with desktop_presence(home):
        asyncio.run(exercise(fixture,connect=connect,engine=engine))
    print('PASS: ephemeral host thread, real local tools, media, all three result saves and context. No model turn.')


def check(home, args):
    env = {k:v for k,v in os.environ.items() if k.upper() in (
        'PATH','TMPDIR','LANG','LC_ALL','USER','LOGNAME','SYSTEMROOT','WINDIR','TEMP','TMP','COMSPEC','PATHEXT')}
    env.update(VIDISTUDIO_SETUP_ISOLATED='1', HOME=str(home), USERPROFILE=str(home), CODEX_HOME=str(home/'.codex'),
               APPDATA=str(home/'AppData'/'Roaming'), LOCALAPPDATA=str(home/'AppData'/'Local'),
               NO_COLOR='1', CODEX_DISABLE_TELEMETRY='1', GIT_ALLOW_PROTOCOL='file', GIT_TERMINAL_PROMPT='0')
    for key in ('APPDATA','LOCALAPPDATA','CODEX_HOME'):
        Path(env[key]).mkdir(parents=True,exist_ok=True)

    def run(*command):
        return subprocess.run(command, env=env, cwd=home, capture_output=True, check=True,
                              timeout=90, encoding='utf-8').stdout

    codex = args.codex
    print(run(codex, '--version').strip(), flush=True)
    if args.engine:
        assert json.loads(run(args.engine, 'assistant-check'))['action'] == 'Install Local Plugin'
        installed = json.loads(run(args.engine, 'assistant-install'))
        assert installed['plugin'].startswith('Installed locally') and not installed['cached'], installed
        registry = home/'.agents/plugins/marketplace.json'
    else:
        folder = home/'Preview'
        unpack(args.local_zip,folder)
        registry = folder/'.agents/plugins/marketplace.json'
        run(codex, 'plugin','marketplace','add',str(folder))
    assert registry.is_file()
    run(codex,'plugin','add',DEFAULT_ID)
    plugins = json.loads(run(codex,'plugin','list','--json'))['installed']
    assert any(p['pluginId'] == DEFAULT_ID and p['installed'] and p['enabled'] for p in plugins)
    verifier = args.engine or args.lifecycle_engine
    if verifier:
        status = json.loads(run(verifier, 'assistant-check'))
        assert status['cached'], 'Vidi Studio could not recognize the desktop client copy.'
        assert (status['tools'], status['gallery']) == (41, 16)
    print('PASS: isolated marketplace installation and enabled copy',flush=True)

    with subprocess.Popen([codex,'app-server','--listen','stdio://'], env=env, cwd=home,
                          stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,
                          text=True,encoding='utf-8',bufsize=1) as child:
        def rpc(method, params, number=None):
            request = dict(method=method,params=params)
            if number is not None:
                request['id'] = number
            child.stdin.write(json.dumps(request)+'\n')
            child.stdin.flush()
            if number is not None:
                for line in child.stdout:
                    result = json.loads(line)
                    if result.get('method')=='mcpServer/elicitation/request':
                        raise AssertionError('Chat language selection must not send a form request.')
                    if result.get('id') == number and 'method' not in result:
                        if 'error' in result:
                            raise RuntimeError('Host rejected '+method)
                        return result['result']
                raise EOFError('Host exited before answering '+method)

        timer = threading.Timer(180 if args.lifecycle_engine else 90, child.terminate)
        timer.start()
        try:
            rpc('initialize', dict(clientInfo=dict(name='vidi-studio-local-test',title='Vidi Studio test',version='1'),
                capabilities=dict(experimentalApi=True,requestAttestation=False)),1)
            rpc('initialized',{})
            info = rpc('plugin/read',dict(pluginName=NAME,marketplacePath=str(registry)),2)['plugin']
            assert {s['name'].split(':')[-1] for s in info['skills'] if s.get('enabled',True)} == SKILLS
            assert info['mcpServers'] == ['vidistudio'], 'The client could not load mcp.json.'
            entries = rpc('mcpServerStatus/list',{},3)['data']
            servers = [s for s in entries if s['name'] == 'vidistudio']
            assert len(servers) == 1, 'No unique Vidi Studio server.'
            server = servers[0]
            assert server.get('serverCapabilities') and server['serverCapabilities']['tools']['listChanged'], 'Server launch failed.'
            assert 'vidistudio://connection/status' in {r['uri'] for r in server['resources']}
            assert not server.get('toolsError') and len(server['tools']) == args.expect
            print('PASS: nine skills, one responsive stdio server, dynamic discovery, connection resource,',
                  args.expect, 'available tools. No model or chat used.')
            if args.practice:
                practice(home, args.lifecycle_engine.resolve(strict=True), args.practice, rpc)
            elif args.lifecycle_engine:
                lifecycle(home, args.lifecycle_engine.resolve(strict=True), env, rpc)
        finally:
            timer.cancel()
            child.stdin.close()
            try:
                child.wait(timeout=8)
            except subprocess.TimeoutExpired:
                child.terminate()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    input_group = parser.add_mutually_exclusive_group(required=True)
    input_group.add_argument('--engine',type=Path,help='Installed Vidi Studio engine with its bundled plugin.')
    input_group.add_argument('--local-zip',type=Path,help='Trusted Local.zip produced by package_assistant_plugin.py.')
    parser.add_argument('--codex', default=shutil.which('codex'),help='Codex CLI executable.')
    parser.add_argument('--expect',type=int,default=0,help='Expected tool count. Quit Vidi Studio for the default test.')
    parser.add_argument('--lifecycle-engine', type=Path,
                        help='Simulate desktop presence with this installed broker. Quit or disable Vidi Studio first.')
    parser.add_argument('--practice',type=Path,help='Use only a trusted practice ZIP and --lifecycle-engine with an ephemeral test thread.')
    args = parser.parse_args()
    if args.practice and not args.lifecycle_engine:
        parser.error('A practice run requires --lifecycle-engine.')
    if args.lifecycle_engine and args.expect:
        parser.error('The lifecycle test starts with zero tools.')
    if not args.codex:
        parser.error('Provide the Codex CLI executable with --codex.')
    if args.engine:
        args.engine = args.engine.resolve(strict=True)
    folder = Path(tempfile.mkdtemp(prefix='Vidi local plugin ')).resolve()
    try:
        check(folder,args)
    finally:
        # A Windows process may still be releasing its executable or a cache file.
        for attempt in range(30):
            try:
                shutil.rmtree(folder)
                break
            except PermissionError:
                if attempt == 29:
                    raise
                time.sleep(.4)
