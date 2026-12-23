"""Local install and GUI lifetime checks. These carry no project information."""
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time

from assistant_contract import Failure, MAX_PACKET, MAX_REQUEST, VERSION

MESSAGES = {
    'not_installed': 'Install Vidi Studio for this computer, then open the app.',
    'incompatible': 'Update Vidi Studio to a version with Connected AI Assistants.',
    'closed': 'Open Vidi Studio to connect the local assistant.',
    'disabled': 'Wait for Vidi Studio to start or reopen the app.',
    'unavailable': 'The local bridge is unavailable. Check Connected AI Assistants in Vidi Studio.',
}


def unavailable(state):
    return dict(available=False, analysis_available=False, editor_open=False, local_editor_open=False, active_project_supported=False, app_version=None, version=VERSION, state=state, authorized=[], message=MESSAGES[state])


def installed():
    if sys.platform == 'darwin':
        app = Path('/Applications/VidiStudio.app/Contents')
        if not (app/'MacOS/VidiStudio').is_file() or not (app/'Info.plist').is_file():
            return None, 'not_installed'
        import plistlib
        try:
            info = plistlib.loads((app/'Info.plist').read_bytes())
            if info.get('CFBundleIdentifier') != 'Varunmanojkumar.VidiStudio':
                return None, 'incompatible'
        except (OSError, ValueError, plistlib.InvalidFileException, AttributeError):
            return None, 'unavailable'
        engine = app/'Resources/Engine/vidistudio-engine'
        return (engine, '') if engine.is_file() and (app/'Resources/ConnectedAssistants.html').is_file() else (None, 'incompatible')
    if os.name == 'nt':
        # Resolve the current user's package, including Store variants and developer registrations.
        # No shell or model-supplied arguments. Do not depend on a versioned WindowsApps path.
        system = Path(os.environ['SystemRoot'])/'System32/WindowsPowerShell/v1.0/powershell.exe'
        query = """[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
        $ErrorActionPreference = 'Stop'
        Get-AppxPackage | Where-Object {
            ($_.Name -eq '7b6f5f53-8ba2-429e-a747-0e2393ce9cee' -and $_.Publisher -eq 'CN=personal') -or
            ($_.SignatureKind -eq 'Store' -and $_.Name -eq '8137VarunManojKumar.VidiStudio' -and
             $_.Publisher -eq 'CN=A6D4F2B8-3AE9-419F-8B4D-B633085A3608')
        } |
          ForEach-Object { if (Test-Path -LiteralPath (Join-Path $_.InstallLocation 'Vidi Studio Windows.exe')) { $_.InstallLocation } }"""
        try:
            info = subprocess.run([str(system), '-NoProfile', '-NonInteractive', '-Command', query],
                                  creationflags=subprocess.CREATE_NO_WINDOW, timeout=10, check=True, capture_output=True)
        except (OSError, subprocess.SubprocessError):
            return None, 'unavailable'
        roots = [Path(row) for row in info.stdout.decode('utf8', 'replace').splitlines() if row.strip()]
        for root in roots:
            if (root/'Assets/ConnectedAssistants.html').is_file() and (root/'engine-bin/vidistudio-engine.exe').is_file():
                return root/'engine-bin/vidistudio-engine.exe', ''
        return None, 'incompatible' if roots else 'not_installed'
    return None, 'not_installed'


def running():
    if os.name == 'nt':
        kernel = ctypes.WinDLL('kernel32')
        kernel.OpenEventW.restype = ctypes.c_void_p
        handle = kernel.OpenEventW(0x100000, False, r'Local\VidiStudio-Desktop-Running-v1')
        if handle:
            kernel.CloseHandle(ctypes.c_void_p(handle))
        return bool(handle)
    import fcntl
    try:
        with (Path.home()/'Library/Application Support/VidiStudio/desktop.lock').open('rb') as f:
            try:
                fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
    except OSError:
        pass
    return False


def listening():
    # Don't start the installed relay just to test whether MCP is enabled.
    # IPC peer verification is still mandatory after this liveness check.
    import assistant_ipc as ipc
    try:
        if os.name == 'nt':
            return bool(ctypes.WinDLL('kernel32').WaitNamedPipeW(ipc.windows_endpoint(), 10))
        return ipc.mac_endpoint().is_socket()
    except (OSError, ValueError):
        return False


class PluginClient:
    """The plugin brings FastMCP and its runtime. Only a live app has project access."""
    def __init__(self):
        self.lock = threading.Lock()
        self.child = None
        self.engine = None
        self.refresh_at = 0
        self.issue = 'not_installed'
        self.retry_at = 0

    def close(self):
        if self.child:
            child = self.child
            self.child = None
            try:
                child.stdin.close()
            except OSError:
                pass
            child.stdout.close()
            try:
                child.wait(timeout=1)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()

    def status(self):
        with self.lock:
            now = time.monotonic()
            if now >= self.refresh_at or (self.engine and not self.engine.is_file()):
                self.engine, self.issue = installed()
                self.refresh_at = now + (60 if self.engine else 8)
            if self.issue or not running():
                self.close()
                return unavailable(self.issue or 'closed')
            if self.child is None and (now < self.retry_at or not listening()):
                return unavailable('disabled')
            try:
                data, _ = self.exchange('get_connection_status', {})
                if (data and data['version'].split('.')[:2] == VERSION.split('.')[:2]
                        and isinstance(data.get('analysis_available'), bool)
                        and 'local_editor_open' in data and 'active_project_supported' in data):
                    return data
                if data:
                    self.close()
                    return unavailable('incompatible')
            except (Failure, OSError, EOFError, ValueError):
                pass
            self.close()
            self.retry_at = now + 2
            return unavailable('disabled')

    def exchange(self, name, args):
        packet = json.dumps(dict(tool=name, args=args), ensure_ascii=False, separators=(',', ':')).encode()+b'\n'
        if len(packet) > MAX_REQUEST:
            raise Failure('Request too large. Submit a smaller range.')
        if not self.child:
            env = {k:v for k,v in os.environ.items() if k.upper() in (
                'HOME','PATH','TMPDIR','TEMP','TMP','USERPROFILE','APPDATA','LOCALAPPDATA','SYSTEMROOT','WINDIR','LANG')}
            self.child = subprocess.Popen([str(self.engine), 'assistant-link'], env=env, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        self.child.stdin.write(packet)
        self.child.stdin.flush()
        line = self.child.stdout.readline(MAX_PACKET*2+1)
        if not line.endswith(b'\n'):
            raise EOFError
        response = json.loads(line)
        if 'error' in response:
            raise Failure(response['error'])
        return response['result'], response.get('blob')

    def call(self, name, args):
        with self.lock:
            if not self.child:
                raise Failure('Reconnect to the active Vidi Studio app.')
            try:
                return self.exchange(name, args)
            except (OSError, EOFError, ValueError):
                self.close()
                raise Failure('The connection ended. Read current project context again.') from None
