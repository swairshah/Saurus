"""Measure the desktop bridge against a private Rex server over a delayed socket."""

from base64 import b64decode, b64encode
from collections import deque
from contextlib import contextmanager
import json
from pathlib import Path
import select
import socket
import subprocess
import threading
import time

from compare import REX, SAURUS, endpoint
from reverse import bridge


@contextmanager
def delayed(lab, rtt):
    # Schedule bytes independently, so a burst pays one round trip rather
    # than an artificial sleep per packet. This covers both control and data.
    path = lab.home / "delayed.sock"
    stop = threading.Event()
    sockets = []

    def forward(src, dst):
        queued = deque()
        try:
            while not stop.is_set():
                while queued and queued[0][0] <= time.monotonic():
                    dst.sendall(queued.popleft()[1])
                wait = max(0, queued[0][0] - time.monotonic()) if queued else 0.05
                if select.select([src], [], [], wait)[0]:
                    data = src.recv(65536)
                    if not data:
                        break
                    queued.append((time.monotonic() + rtt / 2, data))
            dst.shutdown(socket.SHUT_WR)
        except (OSError, ValueError):
            pass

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
            sockets.extend([client, remote])
            for pair in [(client, remote), (remote, client)]:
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


def check():
    rtt = 0.04
    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        # A freshly signed executable may incur one-time macOS launch checks.
        subprocess.run([SAURUS, "--version"], env=lab.env, check=True, capture_output=True, timeout=10)
        for i in range(3):
            name = "lab" + str(i)
            lab("new", name, "--shell=none", "--", "/bin/sh", "-c",
                "stty -echo -icanon; printf ready; exec /bin/cat")
            lab("window", "new", "other", "-s", name, "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        first = json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]
        bid = first["focused_block_id"]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            start = time.monotonic()
            send("saurus.subscribe", label="Delay lab")
            state = until(lambda m: m["type"] == "state")
            assert len(state["state"]["sessions"]) == 3
            connect = time.monotonic() - start
            start = time.monotonic()
            send("saurus.watch", blocks=[bid])
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            assert b"ready" in b64decode(replay["data"])
            attach = time.monotonic() - start

            def burst(repetitions=1):
                text = b"abcdefghijklmnopqrstuvwxyz" * repetitions
                start = time.monotonic()
                ids = [send.start("block.method", block_id=bid, method="write",
                                  args={"base64": b64encode(bytes([b])).decode()}) for b in text]
                echo = b""
                while len(echo) < len(text):
                    chunk = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
                    echo += b64decode(chunk["data"])
                elapsed = time.monotonic() - start
                assert echo == text, echo
                for key in ids:
                    assert send.finish(key)["bytes_written"] == 1
                return elapsed

            typing = burst()
            lab("session", "rename", "lab0", "changed")
            time.sleep(.05)
            busy = burst()
            print(f"{Path(SAURUS).name} at {rtt*1000:.0f} ms RTT, 3 sessions / 6 panes"
                  f" | connect {connect:.3f}s | watch {attach:.3f}s"
                  f" | 26 keys {typing:.3f}s | during refresh {busy:.3f}s", flush=True)
            assert connect < rtt * 20 and typing < rtt * 9 and busy < rtt * 12
            # More than one input queue, including every original receipt.
            burst(12)


if __name__ == "__main__":
    check()
