"""Exercise live control outages and killed forwarding helpers on private servers."""

from contextlib import ExitStack, contextmanager
import json
from pathlib import Path
import socket
import subprocess
import time

from check_remote_latency import delayed
from compare import REX, SAURUS, endpoint


@contextmanager
def process(client, lab, address, *specs, session="links"):
    proc = subprocess.Popen(
        [client, "-S", address, "--autostart=false", "forward", "new", "-s", session, *specs],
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


def saurus(lab, *args, fail=False):
    run = subprocess.run([SAURUS, "-S", lab.address, "--autostart=false", "forward", *args],
                         env=lab.env, cwd=lab.home, text=True, capture_output=True, timeout=8)
    assert bool(run.returncode) == fail, (args, run.stdout, run.stderr)
    return run.stdout


def compare_listing(lab):
    for flags in (["-s", "links"], ["-A"]):
        for form in ([], ["--short=false"], ["-q"], ["--json"]):
            actual = saurus(lab, "ls", *flags, *form)
            expected = lab("forward", "ls", *flags, *form)
            if "--json" in form:
                actual, expected = json.loads(actual), json.loads(expected)
            assert actual == expected, (actual, expected)


def management(server):
    with endpoint(server) as lab, ExitStack() as cleanup:
        lab("new", "links", "--shell=none", "--", "/bin/cat")
        spec = "127.0.0.1:0:127.0.0.1:9006"
        first = cleanup.enter_context(process(REX, lab, lab.address, "-L", spec, "-R", spec))
        a, b = wait_for(lab, first, lambda r: len(r) == 2)
        compare_listing(lab)
        lab("new", "other", "--shell=none", "--", "/bin/cat")
        other = cleanup.enter_context(process(SAURUS, lab, lab.address, "-L", spec, session="other"))
        for _ in range(80):
            if len(lab("forward", "ls", "-A", "-q").splitlines()) == 3:
                break
            time.sleep(.04)
        else:
            raise AssertionError("missing third forward")
        compare_listing(lab)
        close = ["close", "-s", "links"]
        saurus(lab, *close, a["block_id"], "missing", fail=True)
        saurus(lab, *close, "--orphaned")
        assert rows(lab) == [a, b]
        saurus(lab, *close, a["block_id"][-6:], b["block_id"])
        assert first.wait(timeout=5) == 0 and not rows(lab)
        assert other.poll() is None
        saurus(lab, "close", "--all", "-s", "other")
        assert other.wait(timeout=5) == 0
        compare_listing(lab)
    print(f"{Path(server).name} matched Rex forward lists and closed groups by session and ID.", flush=True)


def wait_for(lab, proc, predicate):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        result = rows(lab)
        if predicate(result):
            return result
        if proc is not None and proc.poll() is not None:
            raise AssertionError((proc.returncode, proc.stderr.read()[-500:]))
        time.sleep(.07)
    raise AssertionError(result)


def pair(dest, address, stack):
    if dest.family == socket.AF_UNIX:
        src = stack.enter_context(socket.socket(socket.AF_UNIX))
        src.settimeout(4)
        src.connect(address)
    else:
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


def restart(server, first, second):
    with endpoint(server) as lab, socket.socket() as tcp, socket.socket(socket.AF_UNIX) as unix:
        lab("new", "links", "--shell=none", "--", "/bin/cat")
        tcp.bind(("127.0.0.1", 0))
        unix.bind(str(lab.home / "echo.sock"))
        for dest in (tcp, unix):
            dest.listen()
            dest.settimeout(4)
        with socket.socket() as left, socket.socket() as right:
            for sock in (left, right):
                sock.bind(("127.0.0.1", 0))
            local, remote = left.getsockname()[1], right.getsockname()[1]
        target = f"127.0.0.1:{tcp.getsockname()[1]}"
        fixed = ["-L", f"{local}:{target}", "-R", f"{remote}:{target}",
                 "-L", f"{lab.home}/local.sock:{lab.home}/echo.sock",
                 "-R", f"{lab.home}/remote.sock:{lab.home}/echo.sock"]
        args = [*fixed, "-R", f"0:{target}"]
        with process(first, lab, lab.address, *args) as proc:
            before = wait_for(lab, proc, lambda r: len(r) == 5)
            assert all(b["state"] == "active" for b in before)
            proc.kill()
            proc.wait(timeout=5)
        wait_for(lab, None, lambda r: len(r) == 5 and all(b["state"] == "away" for b in r))
        if second == SAURUS:
            # A partial failure must not delete a previously detached block.
            saurus(lab, "new", "-s", "links", *fixed, "-R", f"{remote}:{target}", fail=True)
            assert {b["block_id"] for b in rows(lab)} == {b["block_id"] for b in before}
        with process(second, lab, lab.address, *args) as proc:
            after = wait_for(lab, proc, lambda r: len(r) == 6 and sum(b["state"] == "active" for b in r) == 5)
            old = {b["block_id"]: b["listen"] for b in before}
            current = {b["block_id"]: b["listen"] for b in after if b["state"] == "active"}
            assert len(old.keys() & current.keys()) == 4
            leftover, = old.keys() - current.keys()
            assert old[leftover].startswith("127.0.0.1:") and old[leftover] not in current.values()
            with ExitStack() as active:
                for key, addr in current.items():
                    assert old.get(key, addr) == addr
                    pair(unix if "/" in addr else tcp, addr, active)
        left, = rows(lab)
        assert left["block_id"] == leftover and left["state"] == "away"
        saurus(lab, "close", "-s", "links", leftover)
        assert not rows(lab)
    print(f"{Path(first).name} restarted by {Path(second).name} on {Path(server).name} preserved fixed TCP and Unix forwards and allocated a fresh dynamic listener.", flush=True)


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
        # Both listeners can be active on the server while the Mac is still
        # receiving its welcome and checking ownership. Exercise that window.
        rtt = .12 if client == SAURUS else .002
        assert cleanup.enter_context(delayed(lab, rtt)) == address
        again = wait_for(lab, proc, lambda r: len(r) == 2 and all(b["state"] == "active" for b in r))
        assert {b["block_id"]: b["listen"] for b in again} == original
        assert {b["client"] for b in again} == {b["client"] for b in data}
        assert all(b["client"] == data[0]["client"] for b in again)
        with ExitStack() as active:
            # Open both directions before waiting for either stream to avoid
            # hiding an early connection_requested event behind the first echo.
            incoming = {}
            for row in again:
                host, port = row["listen"].rsplit(":", 1)
                src = active.enter_context(socket.create_connection((host, int(port)), timeout=4))
                direction = row["direction"][:1].encode()
                incoming[direction] = src
                src.sendall(direction)
            for _ in again:
                dst = active.enter_context(dest.accept()[0])
                dst.settimeout(4)
                direction = dst.recv(1)
                dst.sendall(b"ok")
                assert incoming.pop(direction).recv(2, socket.MSG_WAITALL) == b"ok"
        lab("forward", "close", "-s", "links", again[0]["block_id"])
        left, = wait_for(lab, proc, lambda r: len(r) == 1)
        assert left["block_id"] == again[1]["block_id"]
        with ExitStack() as active:
            pair(dest, left["listen"], active)
        lab("forward", "close", "-s", "links", left["block_id"])
        assert proc.wait(timeout=5) == 0, proc.stderr.read()
        assert not rows(lab)
        print(f"{Path(client).name} → {Path(server).name} resumed the same client, blocks and ports, reset streams and honored individual closes.", flush=True)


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
        # Stop the helper as soon as the server restores the listener, while
        # its welcome and ownership replies may still be in flight.
        assert cleanup.enter_context(delayed(lab, .17)) == address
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
        for first, second in ((SAURUS, SAURUS), (REX, SAURUS), (SAURUS, REX)):
            restart(server, first, second)
        management(server)
        for destroy in (False, True):
            removed_during_outage(server, destroy)
