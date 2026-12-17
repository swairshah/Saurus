"""A JSON-lines client for ``saurus bridge``, the desktop app's connection to a server."""

from contextlib import contextmanager
import json
import queue
import subprocess
import threading
import time


@contextmanager
def bridge(cmd, env, *, raw=False, recovery_token=None, disconnect=False):
    argv = [*cmd, "bridge"]
    if raw:
        argv.append("--raw")
    if recovery_token is not None:
        assert not raw
        argv.append("--desktop-recovery")
    proc = subprocess.Popen(argv, env=env, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    inbox = queue.Queue()
    history = []
    serial = 0

    def read():
        try:
            for line in proc.stdout:
                inbox.put(json.loads(line))
        finally:
            inbox.put(None)

    threading.Thread(target=read, daemon=True).start()

    def until(predicate):
        deadline = time.monotonic() + 8
        while True:
            for i, msg in enumerate(history):
                if predicate(msg):
                    return history.pop(i)
            try:
                msg = inbox.get(timeout=max(0, deadline - time.monotonic()))
            except queue.Empty:
                raise TimeoutError(f"bridge timeout with {len(history)} unrelated messages") from None
            if msg is None:
                raise ValueError(proc.stderr.read(2048).decode())
            if msg.get("error") and not predicate(msg):
                raise ValueError(msg["error"]["message"])
            history.append(msg)

    def start(api, **payload):
        nonlocal serial
        serial += 1
        msg = dict(type="request", id=str(serial), method=api, payload=payload)
        proc.stdin.write(json.dumps(msg).encode() + b"\n")
        proc.stdin.flush()
        return str(serial)

    def finish(key, error=None):
        msg = until(lambda m: m.get("type") == "response" and m.get("id") == key)
        if error:
            assert msg.get("error", {}).get("code") == error, msg
            return msg["error"]
        if msg.get("error"):
            raise ValueError(msg["error"]["message"])
        return msg.get("payload", {})

    def send(api, **payload):
        return finish(start(api, **payload))

    send.start = start
    send.finish = finish

    try:
        if recovery_token is not None:
            proc.stdin.write(recovery_token.encode() + b"\n")
            proc.stdin.flush()
        yield send, until
        if disconnect:
            assert recovery_token is not None
            proc.stdin.write(b'{"type":"saurus.disconnect"}\n')
            proc.stdin.flush()
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
            raise
    if disconnect:
        assert proc.returncode == 0, proc.stderr.read(2048)
