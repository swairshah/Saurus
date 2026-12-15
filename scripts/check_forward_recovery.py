"""Drop the network underneath live loopback forwards without killing either CLI."""

from contextlib import ExitStack, contextmanager
import json
from pathlib import Path
import socket
import subprocess
import time

from check_remote_latency import delayed
from compare import REX, SAURUS, endpoint


@contextmanager
def process(client, lab, address, *specs):
    proc = subprocess.Popen(
        [client, "-S", address, "--autostart=false", "forward", "new", "-s", "links", *specs],
        env=lab.env, cwd=lab.home, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    try:
        yield proc
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


def rows(lab):
    return json.loads(lab("forward", "ls", "-s", "links", "--json"))["forwards"]


def wait_for(lab, proc, predicate):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        result = rows(lab)
        if predicate(result):
            return result
        if proc.poll() is not None:
            raise AssertionError((proc.returncode, proc.stderr.read()[-500:]))
        time.sleep(.07)
    raise AssertionError(result)


def pair(dest, address, stack):
    host, port = address.rsplit(":", 1)
    src = stack.enter_context(socket.create_connection((host, int(port)), timeout=4))
    dst = stack.enter_context(dest.accept()[0])
    dst.settimeout(4)
    src.sendall(b"request")
    assert dst.recv(7, socket.MSG_WAITALL) == b"request"
    dst.sendall(b"response")
    assert src.recv(8, socket.MSG_WAITALL) == b"response"
    return src, dst


def disconnected(sock):
    try:
        assert sock.recv(1) == b""
    except (ConnectionResetError, BrokenPipeError):
        pass


def recover(client, server):
    with endpoint(server) as lab, socket.socket() as dest, ExitStack() as cleanup:
        dest.bind(("127.0.0.1", 0))
        dest.listen()
        dest.settimeout(4)
        lab("new", "links", "--shell=none", "--", "/bin/cat")
        spec = f"127.0.0.1:0:127.0.0.1:{dest.getsockname()[1]}"
        link = ExitStack()
        cleanup.callback(link.close)
        address = link.enter_context(delayed(lab, .002))
        proc = cleanup.enter_context(process(client, lab, address, "-L", spec, "-R", spec))
        data = wait_for(lab, proc, lambda r: len(r) == 2 and all(b["state"] == "active" for b in r))
        original = {b["block_id"]: b["listen"] for b in data}
        assert {b["direction"] for b in data} == {"local", "remote"}
        connections = [pair(dest, addr, cleanup) for addr in original.values()]
        link.close()
        (lab.home / "delayed.sock").unlink()
        for source, target in connections:
            disconnected(source)
            disconnected(target)
        wait_for(lab, proc, lambda r: len(r) == 2 and all(b["state"] == "away" for b in r))
        # Keep the server unreachable through at least the first retry.
        time.sleep(.4)
        assert cleanup.enter_context(delayed(lab, .002)) == address
        again = wait_for(lab, proc, lambda r: len(r) == 2 and all(b["state"] == "active" for b in r))
        assert {b["block_id"]: b["listen"] for b in again} == original
        with ExitStack() as active:
            for addr in original.values():
                pair(dest, addr, active)
        lab("forward", "close", "-s", "links", again[0]["block_id"])
        left, = wait_for(lab, proc, lambda r: len(r) == 1)
        assert left["block_id"] == again[1]["block_id"]
        with ExitStack() as active:
            pair(dest, left["listen"], active)
        lab("forward", "close", "-s", "links", left["block_id"])
        assert proc.wait(timeout=5) == 0, proc.stderr.read()
        assert not rows(lab)
        print(f"{Path(client).name} → {Path(server).name} reclaimed both blocks and ports, reset streams and honored individual closes.", flush=True)


def removed_during_outage(server, destroy):
    with endpoint(server) as lab, ExitStack() as cleanup:
        lab("new", "links", "--shell=none", "--", "/bin/cat")
        with delayed(lab, .002) as address:
            spec = "127.0.0.1:0:127.0.0.1:9011"
            proc = cleanup.enter_context(process(SAURUS, lab, address, "-L", spec, "-R", spec))
            before = wait_for(lab, proc, lambda r: len(r) == 2)
        (lab.home / "delayed.sock").unlink()
        wait_for(lab, proc, lambda r: len(r) == 2 and all(b["state"] == "away" for b in r))
        if destroy:
            lab("kill", "links")
            lab("new", "links", "--shell=none", "--", "/bin/cat")
        else:
            lab("forward", "close", "-s", "links", before[0]["block_id"])
        assert cleanup.enter_context(delayed(lab, .002)) == address
        if destroy:
            assert proc.wait(timeout=10) == 3, proc.stderr.read()
            assert not rows(lab)
        else:
            left, = wait_for(lab, proc, lambda r: len(r) == 1 and r[0]["state"] == "active")
            assert left["block_id"] == before[1]["block_id"]
            proc.terminate()
            assert proc.wait(timeout=5) == 0
            assert not rows(lab)
    print(f"{Path(server).name} respected offline removal of the {'session' if destroy else 'forward'}.", flush=True)


if __name__ == "__main__":
    for client in (REX, SAURUS):
        for server in (REX, SAURUS):
            recover(client, server)
    for server in (REX, SAURUS):
        for destroy in (False, True):
            removed_during_outage(server, destroy)
