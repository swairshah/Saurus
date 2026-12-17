"""A Unix-socket proxy that delays, gates and meters traffic to a lab server."""

from collections import deque
from contextlib import contextmanager
import errno
import json
import select
import socket
import threading
import time

from lab.server import SAURUS, endpoint


@contextmanager
def delayed(lab, rtt, *, reply_gate=None, connections=None, meter=None, stranded=None):
    # Schedule bytes independently, so a burst pays one round trip rather
    # than an artificial sleep per packet. This covers both control and data.
    path = lab.home / "delayed.sock"
    stop = threading.Event()
    sockets = []

    def forward(src, dst, gate=None, downstream=False):
        queued = deque()
        probe = meter is not None and not downstream
        data_request = b"GET /api/data"
        prefix = b""
        try:
            while not stop.is_set():
                while queued and queued[0][0] <= time.monotonic():
                    while gate is not None and not gate.wait(.05):
                        if stop.is_set():
                            return
                    dst.sendall(queued.popleft()[1])
                wait = max(0, queued[0][0] - time.monotonic()) if queued else 0.05
                if select.select([src], [], [], wait)[0]:
                    data = src.recv(65536)
                    if not data:
                        # Simulate a lost link where the server still thinks
                        # the client is connected until a replacement arrives.
                        if stranded is not None:
                            if not downstream and src in stranded:
                                return
                            if downstream and dst in stranded:
                                stranded[dst].set()
                        # A graceful EOF follows the final frame. Preserve
                        # its delivery time unless the test cuts the link.
                        while queued:
                            due, chunk = queued.popleft()
                            if stop.wait(max(0, due - time.monotonic())):
                                return
                            dst.sendall(chunk)
                        break
                    if downstream and meter is not None:
                        meter.record(dst, len(data))
                    if probe and len(prefix) < len(data_request):
                        # Identify a terminal connection from the request path
                        # alone, even if the HTTP request arrives in pieces.
                        prefix += data[:len(data_request)-len(prefix)]
                        if prefix == data_request:
                            meter.open_data(src)
                    queued.append((time.monotonic() + rtt / 2, data))
            dst.shutdown(socket.SHUT_WR)
        except (OSError, ValueError):
            pass
        finally:
            if probe:
                meter.close_data(src)

    def accept():
        while not stop.is_set():
            try:
                client, _ = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            remote = socket.socket(socket.AF_UNIX)
            remote.connect(str(lab.home / "server.sock"))
            if connections is not None:
                connections.append(time.monotonic())
            if meter is not None:
                meter.accept(client)
            sockets.extend([client, remote])
            # Some tests delay only sockets accepted after the initial mount.
            gate = reply_gate() if callable(reply_gate) else reply_gate
            for pair in [(client, remote), (remote, client, gate, True)]:
                threading.Thread(target=forward, args=pair, daemon=True).start()

    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        listener.listen()
        listener.settimeout(.1)
        worker = threading.Thread(target=accept, daemon=True)
        worker.start()
        try:
            yield "unix://" + str(path)
        finally:
            stop.set()
            worker.join(timeout=1)
            for s in sockets:
                s.close()


class Meter:
    def __init__(self):
        self.peers = set()
        self.streams = set()
        self.data_bytes = 0
        self.total = 0
        self.lock = threading.Lock()

    def accept(self, client):
        # macOS LOCAL_PEERPID on the fixture's own Unix socket.
        try:
            peer = client.getsockopt(0, 2)
        except OSError as error:
            # A speculative display can be cancelled before accept().
            # Keep accepting the next control and terminal connections.
            if error.errno == errno.ENOTCONN:
                return
            raise
        with self.lock:
            self.peers.add(peer)

    def __contains__(self, pid):
        with self.lock:
            return pid in self.peers

    @property
    def bytes(self):
        with self.lock:
            return self.total

    def open_data(self, client):
        with self.lock:
            self.streams.add(client)

    def close_data(self, client):
        with self.lock:
            self.streams.discard(client)

    def data(self):
        with self.lock:
            return self.streams.copy(), self.data_bytes

    def record(self, client, size):
        with self.lock:
            self.total += size
            if client in self.streams:
                self.data_bytes += size


def metered_profile(stack, lab, primary, address):
    if primary:
        # Isolate desktop discovery from the test's own unmetered CLI calls.
        def local(*args):
            return lab(*args)
        root = lab.home / "client"
        root.mkdir()
        (root / "server.sock").symlink_to(address.removeprefix("unix://"))
        (root / "init.lua").touch()
        local.home, local.address = root, address
        local.env = {k: v.replace(str(lab.home), str(root)) for k, v in lab.env.items()}
    else:
        local = stack.enter_context(endpoint(SAURUS))
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        local("api", "call", "hosts.put",
              json.dumps({"host": {"label": "Metered", "endpoints": [address]}}))
    return local
