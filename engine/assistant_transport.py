"""App-installed relay. Enforces the same peer check in both directions."""
import json
import sys
import threading

import assistant_ipc as ipc
from assistant_contract import CLOSED, Failure, MAX_REQUEST, VERSION, validate


class Client:
    def __init__(self):
        self.channel = None
        self.lock = threading.Lock()

    def close(self):
        with self.lock:
            if self.channel:
                self.channel.close()
                self.channel = None

    def call(self, name, arguments):
        request = validate(name, arguments)
        with self.lock:
            # Revocation and editor changes drop the authenticated channel.
            # Reconnect for discovery only. Never replay a project action.
            reconnect = self.channel is not None and name == 'get_connection_status'
            for attempt in range(2 if reconnect else 1):
                try:
                    reply = self._exchange(name, request)
                    break
                except Failure:
                    raise
                except Exception:
                    if self.channel:
                        self.channel.close()
                        self.channel = None
                    if name != 'get_connection_status':
                        raise Failure(CLOSED) from None
                    if not reconnect or attempt:
                        return None, None
        if 'error' in reply:
            raise Failure(reply['error'])
        return reply['result'], reply.get('blob')

    def _exchange(self, name, request):
        if self.channel is None:
            self.channel = ipc.connect()
            self.ticket = self.channel.receive(512)['ticket']
        self.channel.send(dict(ticket=self.ticket, tool=name, args=request.model_dump()), MAX_REQUEST)
        reply = self.channel.receive()
        self.ticket = reply['ticket']
        return reply


def relay():
    client = Client()
    while line := sys.stdin.buffer.readline(MAX_REQUEST + 1):
        if len(line) > MAX_REQUEST or not line.endswith(b'\n'):
            return
        try:
            data = json.loads(line)
            result, blob = client.call(data['tool'], data['args'])
            reply = dict(result=result, blob=blob)
        except Failure as exc:
            reply = dict(error=str(exc))
        except Exception:
            return
        print(json.dumps(reply, ensure_ascii=True, separators=(',', ':')), flush=True)
