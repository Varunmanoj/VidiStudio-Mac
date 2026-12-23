"""Authenticated OS streams. Both endpoints run the same installed engine image.

Only bounded JSON messages cross this boundary. Never unpickle client data.
"""
import ctypes
import json
import os
from pathlib import Path
import socket
import stat
import struct
import sys

from assistant_contract import Failure, MAX_PACKET

if os.name == 'nt':
    import win32api
    import win32file
    import win32pipe
    import win32security
    import pywintypes


def encode(data, limit=MAX_PACKET):
    packet = json.dumps(data, allow_nan=False, ensure_ascii=False, separators=(',', ':')).encode()
    if len(packet) > limit:
        raise Failure('Response too large. Request fewer rows or a shorter clip.')
    return struct.pack('!I', len(packet)) + packet


def mac_endpoint():
    # A deterministic path short enough for sockaddr_un, even with long home names.
    base = Path('/private/tmp' if sys.platform == 'darwin' else '/tmp') / f'vidistudio-{os.getuid()}'
    base.mkdir(mode=0o700, exist_ok=True)
    info = base.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise PermissionError
    return base/'assistant-v1.sock'


def windows_user():
    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), 8)
    return win32security.GetTokenInformation(token, win32security.TokenUser)[0]


def windows_endpoint():
    return r'\\.\pipe\VidiStudio-Assistant-v1-' + win32security.ConvertSidToStringSid(windows_user())


def verify(stream, server):
    own = sys.executable
    if os.name == 'nt':
        api = ctypes.WinDLL('kernel32', use_last_error=True)
        get_pid = api.GetNamedPipeClientProcessId if server else api.GetNamedPipeServerProcessId
        pid_value = ctypes.c_ulong()
        if not get_pid(ctypes.c_void_p(int(stream)), ctypes.byref(pid_value)):
            raise PermissionError
        pid = pid_value.value
        process = win32api.OpenProcess(0x1000, False, pid)
        token = win32security.OpenProcessToken(process, 8)
        if win32security.GetTokenInformation(token, win32security.TokenUser)[0] != windows_user():
            raise PermissionError
        length = ctypes.c_ulong(32768)
        value = ctypes.create_unicode_buffer(length.value)
        if not api.QueryFullProcessImageNameW(ctypes.c_void_p(int(process)), 0, value, ctypes.byref(length)):
            raise PermissionError
        image = value.value
        length.value = 32768
        if not api.QueryFullProcessImageNameW(ctypes.c_void_p(-1), 0, value, ctypes.byref(length)):
            raise PermissionError
        own = value.value
    elif sys.platform == 'darwin':
        libc = ctypes.CDLL(None)
        uid, gid = ctypes.c_uint(), ctypes.c_uint()
        if libc.getpeereid(stream.fileno(), ctypes.byref(uid), ctypes.byref(gid)) or uid.value != os.geteuid():
            raise PermissionError
        pid = stream.getsockopt(0, 2)  # SOL_LOCAL, LOCAL_PEERPID
        buffer = ctypes.create_string_buffer(4096)
        if libc.proc_pidpath(pid, buffer, len(buffer)) <= 0:
            raise PermissionError
        image = os.fsdecode(buffer.value)
        if libc.proc_pidpath(os.getpid(), buffer, len(buffer)) <= 0:
            raise PermissionError
        own = os.fsdecode(buffer.value)
    else:  # local development tests
        pid, uid, _ = struct.unpack('3i', stream.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if uid != os.geteuid():
            raise PermissionError
        image = os.readlink(f'/proc/{pid}/exe')
    if not os.path.samefile(image, own):
        raise PermissionError
    return pid


class Channel:
    def __init__(self, stream, server):
        self.stream = stream
        try:
            self.pid = verify(stream, server)
        except Exception:
            self.close()
            raise PermissionError from None

    def read(self, count):
        buf = bytearray()
        while len(buf) < count:
            amount = min(count - len(buf), 65536)
            if os.name == 'nt':
                chunk = win32file.ReadFile(self.stream, amount)[1]
            else:
                chunk = self.stream.recv(amount)
            if not chunk:
                raise EOFError
            buf.extend(chunk)
        return bytes(buf)

    def receive(self, limit=MAX_PACKET):
        length, = struct.unpack('!I', self.read(4))
        if not 0 < length <= limit:
            raise ValueError
        value = json.loads(self.read(length))
        if not isinstance(value, dict):
            raise ValueError
        return value

    def send(self, value, limit=MAX_PACKET):
        packet = encode(value, limit)
        if os.name == 'nt':
            for i in range(0, len(packet), 65536):
                win32file.WriteFile(self.stream, packet[i:i+65536])
        else:
            self.stream.sendall(packet)

    def close(self):
        if os.name == 'nt':
            try:
                win32file.CancelIoEx(self.stream, None)
            except Exception:
                pass
            self.stream.Close()
        else:
            try:
                self.stream.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.stream.close()


def connect():
    if os.name == 'nt':
        # Identification only. Do not let a pipe server impersonate the caller.
        stream = win32file.CreateFile(windows_endpoint(), 0xc0000000, 0, None, 3, 0x110000, None)
    else:
        stream = socket.socket(socket.AF_UNIX)
        stream.settimeout(125)
        try:
            stream.connect(str(mac_endpoint()))
        except Exception:
            stream.close()
            raise
    return Channel(stream, False)


class Listener:
    def __init__(self):
        if os.name == 'nt':
            self.name = windows_endpoint()
            self.first = self.pipe(True)
            return
        self.path = mac_endpoint()
        self.guard = open(self.path.with_suffix('.lock'), 'a+b')
        import fcntl
        fcntl.flock(self.guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if self.path.exists() and not stat.S_ISSOCK(self.path.lstat().st_mode):
            raise PermissionError
        self.path.unlink(missing_ok=True)
        self.stream = socket.socket(socket.AF_UNIX)
        self.stream.bind(str(self.path))
        self.path.chmod(0o600)
        self.stream.listen(8)

    def pipe(self, first):
        dacl = win32security.ACL()
        dacl.AddAccessAllowedAce(win32security.ACL_REVISION, 0x1f01ff, windows_user())
        attributes = pywintypes.SECURITY_ATTRIBUTES()
        attributes.SECURITY_DESCRIPTOR.SetSecurityDescriptorDacl(True, dacl, False)
        return win32pipe.CreateNamedPipe(self.name, win32pipe.PIPE_ACCESS_DUPLEX |
            (0x80000 if first else 0), 0x8, 16, 65536, 65536, 1000, attributes)  # reject remote clients

    def accept(self):
        if os.name == 'nt':
            stream = self.first or self.pipe(False)
            self.first = None
            try:
                win32pipe.ConnectNamedPipe(stream, None)
            except pywintypes.error as exc:
                if exc.winerror != 535:  # ERROR_PIPE_CONNECTED
                    stream.Close()
                    raise
        else:
            stream, _ = self.stream.accept()
        return Channel(stream, True)

    def close(self):
        if os.name != 'nt':
            self.stream.close()
            self.path.unlink(missing_ok=True)
            self.guard.close()
