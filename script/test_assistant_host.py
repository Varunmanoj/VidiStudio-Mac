"""Verify a trusted local Vidi Studio build in an isolated Codex host. Practice uses a temporary thread. No online model calls."""
import argparse
from contextlib import contextmanager, nullcontext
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
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'engine'))
    from assistant_contract import TOOLS
    requests = count(10)
    thread = rpc('thread/start', dict(cwd=str(home), ephemeral=True), next(requests))['thread']['id']
    def expect(connected, opened=False, local=False):
        number = len(TOOLS) if connected else 0
        deadline = time.monotonic()+17
        while True:
            servers = rpc('mcpServerStatus/list', {}, next(requests))['data']
            server, = [s for s in servers if s['name'] == 'vidistudio']
            actual = len(server['tools'])
            # The unchanged count alone cannot tell us whether the host saw
            # the transition. Read this thread's live state before moving on.
            resource = rpc('mcpServer/resource/read', dict(server='vidistudio', threadId=thread,
                            uri='vidistudio://connection/status'), next(requests))
            state = json.loads(resource['contents'][0]['text'])
            observed = (state['available'], state['editor_open'], state['local_editor_open'])
            if (not server.get('toolsError') and actual == number
                    and observed == (connected, opened, local)):
                if connected:
                    assert set(server['tools']) == set(TOOLS)
                assert state['analysis_available'] == local
                print('Host reports', actual, 'tools. Connected, editor, local:', observed, flush=True)
                return
            if time.monotonic() >= deadline:
                raise AssertionError(f'Expected {number} tools, host reported {actual} with state {observed}.')
            time.sleep(1)
    with desktop_fixture(home, engine, env) as editor:
        for opened, local in [(False, False), (True, True), (True, False), (True, True), (False, False)]:
            editor(opened, local)
            expect(True, opened, local)
    expect(False)
    print('PASS: host discovery with simulated gallery, local and YouTube editors and app close. No project opened.')


def check_playback(home, name, rpc):
    """Opt-in metadata check on an existing project. No model turn or media request."""
    from itertools import count
    ids = count(10)
    thread = rpc('thread/start', dict(cwd=str(home), ephemeral=True, sandbox='read-only'), next(ids))['thread']
    def read(tool, **args):
        assert tool in ('list_projects','check_local_playback_video','get_project_details')
        response = rpc('mcpServer/tool/call', dict(threadId=thread['id'], server='vidistudio',
                                                  tool=tool, arguments=args), next(ids))
        if response.get('isError'):
            raise RuntimeError('Read failed or was denied: ' + tool)
        return response['structuredContent']

    matches = []
    offset = 0
    while offset is not None:
        page = read('list_projects', open_only=False, offset=offset)
        matches.extend(row for row in page['projects'] if row['source_type']=='youtube'
                       and row['name'].casefold()==name.casefold())
        offset = page['next_offset']
    if len(matches) != 1:
        raise RuntimeError(f'Expected one matching YouTube project. Found {len(matches)}.')
    key = matches[0]['library_project_id']
    status = read('check_local_playback_video', library_project_id=key)
    details = read('get_project_details', library_project_id=key)
    assert status['source_type']=='youtube' and status['name']==matches[0]['name']
    assert all(details[k]==v for k,v in status.items()) and details['read_only']
    print(json.dumps(status, ensure_ascii=True))
    assert matches[0]['processing_supported']==status['processing_supported']
    print('PASS: list, playback status and project details agree. No processing requested.')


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


@contextmanager
def chat_catalog(home):
    """Run one scripted turn against loopback. No provider, project access or tool invocation."""
    from http.server import BaseHTTPRequestHandler, HTTPServer
    import re

    # mcpServerStatus/list can report every tool even when the chat drops
    # definitions. Inspect the same deferred inventory used by the assistant.
    observed = []
    expression = ('text(ALL_TOOLS.map(t => t.name)'
                  '.filter(name => name.startsWith("mcp__vidistudio__")))')
    class Response(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            outputs = [item for item in request['input'] if item.get('call_id') == 'catalog'
                       and item['type'] == 'custom_tool_call_output']
            if outputs:
                observed.extend(re.findall(r'mcp__vidistudio__([a-z0-9_]+)', json.dumps(outputs)))
                item = dict(type='message', id='msg_1', role='assistant',
                            content=[dict(type='output_text', text='Done.')])
            else:
                item = dict(type='custom_tool_call', name='exec', id='ct_1',
                            call_id='catalog', input=expression)
            response = dict(id='resp_2' if outputs else 'resp_1')
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            for event in [dict(type='response.created', response=response),
                          dict(type='response.output_item.added', output_index=0, item=item),
                          dict(type='response.output_item.done', output_index=0, item=item),
                          dict(type='response.completed', response=dict(response, output=[item]))]:
                self.wfile.write(f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode())

    # Only the temporary profile has this provider. Install the plugin through
    # its marketplace, since a standalone MCP registration has different limits.
    with HTTPServer(('127.0.0.1', 0), Response) as server:
        config = home/'.codex'/'config.toml'
        config.parent.mkdir(exist_ok=True)
        with config.open('x', encoding='utf-8') as file:
            file.write(f'''model_provider="fixture"
model="gpt-5.4"
[model_providers.fixture]
name="fixture"
base_url="http://127.0.0.1:{server.server_port}/v1"
wire_api="responses"
[features]
code_mode=true
code_mode_only=true
''')
        # The live Mac app holds its presence lock in the real user's home.
        # The isolated host needs its own marker. Windows uses a session event.
        with desktop_presence(home) if sys.platform == 'darwin' else nullcontext():
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            try:
                yield observed
            finally:
                server.shutdown()
                worker.join()


def check(home, args, observed=None):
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
        assert (status['tools'], status['gallery']) == (45, 21)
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

        timer = threading.Timer(300 if args.check_playback else 180 if args.lifecycle_engine else 90, child.terminate)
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
            assert not server.get('toolsError') and len(server['tools']) == args.expect, (server.get('toolsError'),len(server['tools']),args.expect)
            print('PASS: nine skills, one responsive stdio server, dynamic discovery, connection resource,',
                  args.expect, 'available tools. No model or chat used.')
            if observed is not None:
                sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'engine'))
                from assistant_contract import TOOLS
                assert set(server['tools']) == set(TOOLS)
                thread = rpc('thread/start', dict(cwd=str(home), ephemeral=True, sandbox='read-only'), 4)['thread']
                rpc('turn/start', dict(threadId=thread['id'], input=[dict(type='text', text='List tool names')]), 5)
                for line in child.stdout:
                    if json.loads(line).get('method') == 'turn/completed':
                        break
                else:
                    raise RuntimeError('Host exited before completing the catalog check.')
                assert sorted(observed) == sorted(TOOLS), (len(observed), set(TOOLS) ^ set(observed))
                print('PASS: chat exposed all', len(observed), 'Vidi Studio tools by exact name.')
            elif args.check_playback:
                check_playback(home, args.check_playback, rpc)
            elif args.practice:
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
    parser.add_argument('--chat-catalog', action='store_true',
                        help='Compare the chat tool inventory with the server while Vidi Studio is running.')
    parser.add_argument('--check-playback', metavar='NAME', help='Check one named YouTube project in the running app. Metadata only.')
    args = parser.parse_args()
    if args.check_playback:
        if args.lifecycle_engine or args.chat_catalog or args.practice:
            parser.error('Use a separate host for a real project metadata check.')
        args.expect = 45
    if args.chat_catalog:
        if args.lifecycle_engine or args.expect not in (0, 45):
            parser.error('The chat check requires a running app and a connected catalog.')
        args.expect = 45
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
        if args.check_playback and sys.platform == 'darwin':
            # Observe the running app's real lock without sharing the rest of the profile.
            marker = Path('Library/Application Support/VidiStudio/desktop.lock')
            (folder/marker).parent.mkdir(parents=True, exist_ok=True)
            (folder/marker).symlink_to((Path.home()/marker).resolve(strict=True))
        with chat_catalog(folder) if args.chat_catalog else nullcontext() as observed:
            check(folder, args, observed)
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
