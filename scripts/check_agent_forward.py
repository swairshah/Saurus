"""Session-scoped Unix forwarding with only disposable sockets and opaque test bytes."""

from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
import time
from unittest.mock import patch

from check_remote_latency import delayed
from compare import REX, SAURUS, endpoint


@contextmanager
def fixture(path):
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        listener.listen()
        listener.settimeout(3)
        yield listener


def exchange(name, listener):
    # Test that a terminal's original path leads to the intended fixture.
    # No SSH application, personal agent or signing operation is involved.
    with socket.socket(socket.AF_UNIX) as local:
        local.settimeout(3)
        local.connect(name)
        local.sendall(b"test-request")
        with listener.accept()[0] as remote:
            remote.settimeout(3)
            request = remote.recv(12, socket.MSG_WAITALL)
            assert request == b"test-request", request
            remote.sendall(b"test-response")
            assert local.recv(13, socket.MSG_WAITALL) == b"test-response"


def shell(lab, label, *args):
    out = lab.home / label
    result = json.loads(lab(*args, "--json", "--shell=none", "--", "/bin/sh", "-c",
                            'printf %s "$SSH_AUTH_SOCK" > "$1"; exec /bin/cat', "sh", str(out)))
    for _ in range(150):
        if out.is_file() and out.stat().st_size:
            return result, out.read_text()
        time.sleep(.02)
    raise AssertionError("terminal did not report its socket")


@contextmanager
def forward(client, lab, name, explicit, address=None, session="one"):
    args = [client, "-S", address or lab.address, "--autostart=false", "forward", "ssh-agent"]
    if session:
        args.extend(("-s", session))
    env = dict(lab.env)
    if explicit:
        args.extend(("--agent", name))
    else:
        env["SSH_AUTH_SOCK"] = name
    proc = subprocess.Popen(args, env=env, cwd=lab.home, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        yield proc
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


def wait_for(lab, name, state, proc=None):
    rows = []
    for _ in range(80):
        if proc is not None and proc.poll() is not None:
            raise AssertionError(proc.communicate()[1][:250])
        try:
            rows = json.loads(lab("forward", "ls", "-s", "one", "--json"))["forwards"]
        except ValueError as exc:
            # The reference CLI lists IDs and then queries each block. A
            # replacement may remove the previous ID between those calls.
            if "asking tunnel block" not in str(exc) or "got 0" not in str(exc):
                raise
            time.sleep(.025)
            continue
        if not state and not rows:
            return
        if len(rows) == 1 and (name is None or rows[0].get("connect") == name) and rows[0]["state"] == state:
            return rows[0]
        time.sleep(.025)
    raise AssertionError((name, state, rows))


def check(server, client):
    with ExitStack() as stack:
        tmp = Path(stack.enter_context(tempfile.TemporaryDirectory(dir="/tmp")))
        server_sock, alpha, beta = [
            stack.enter_context(fixture(tmp / name)) for name in ("default", "alpha", "beta")
        ]
        stack.enter_context(patch.dict(os.environ, SSH_AUTH_SOCK=server_sock.getsockname()))
        lab = stack.enter_context(endpoint(server))
        one, first = shell(lab, "first", "new", "one")
        two, other = shell(lab, "other", "new", "two")
        exchange(first, server_sock)
        name = alpha.getsockname()
        active = stack.enter_context(forward(client, lab, name, False))
        row = wait_for(lab, name, "active", active)
        data = json.loads(lab("block", "call", "info", "-b", row["block_id"]))
        assert data["ssh_agent"] and data["flavor"] == "listen"
        assert data["client_target"] == name and "requested_path" not in data
        if client == server == SAURUS:
            with forward(client, lab, first, False) as loop:
                error = loop.communicate(timeout=3)[1]
                assert loop.returncode and b"back to itself" in error, error
            assert wait_for(lab, name, "active", active)["block_id"] == row["block_id"]
        exchange(first, alpha)
        exchange(other, server_sock)
        _, late = shell(lab, "late", "window", "new", "-s", "one")
        assert first != late
        exchange(late, alpha)

        # Only the transferred window must change agents.
        move = dict(session_id=one["session_id"], to_session_id=two["session_id"],
                    window_id=one["initial_windows"][0]["window_id"])
        lab("api", "call", "session.transfer_window", json.dumps(move))
        exchange(first, server_sock)
        exchange(late, alpha)

        name = beta.getsockname()
        replacement = stack.enter_context(forward(client, lab, name, True))
        new = wait_for(lab, name, "active", replacement)
        assert active.wait(timeout=4) == 0
        assert new["block_id"] != row["block_id"]
        exchange(late, beta)
        replacement.kill()
        replacement.wait()
        away = wait_for(lab, name, "away")
        # Losing the client must not silently switch to the server agent.
        with socket.socket(socket.AF_UNIX) as local:
            local.settimeout(2)
            local.connect(late)
            try:
                assert not local.recv(1)
            except ConnectionResetError:
                pass
        recovered = stack.enter_context(forward(client, lab, name, True))
        resumed = wait_for(lab, name, "active", recovered)
        assert resumed["block_id"] == away["block_id"] == new["block_id"]
        exchange(late, beta)
        lab("forward", "close", "-s", "one", resumed["block_id"])
        assert recovered.wait(timeout=4) == 0
        wait_for(lab, "", "")
        exchange(late, server_sock)
        with forward(client, lab, alpha.getsockname(), True) as final:
            wait_for(lab, alpha.getsockname(), "active", final)
            exchange(late, alpha)
        wait_for(lab, "", "")
        exchange(late, server_sock)
        print(f"{Path(client).name} → {Path(server).name} passed existing and new terminals, "
              "window transfer, replacement, crash recovery, close and interrupt.", flush=True)


def reconnect(server, successor):
    with ExitStack() as stack:
        tmp = Path(stack.enter_context(tempfile.TemporaryDirectory(dir="/tmp")))
        alpha = stack.enter_context(fixture(tmp / "alpha"))
        beta = stack.enter_context(fixture(tmp / "beta"))
        stack.enter_context(patch.dict(os.environ, SSH_AUTH_SOCK=""))
        lab = stack.enter_context(endpoint(server))
        _, path = shell(lab, "first", "new", "one")
        link = stack.enter_context(ExitStack())
        addr = link.enter_context(delayed(lab, .002))
        target = alpha.getsockname()
        proc = stack.enter_context(forward(SAURUS, lab, target, True, addr, session=None))
        before = wait_for(lab, target, "active", proc)
        exchange(path, alpha)
        link.close()
        (lab.home / "delayed.sock").unlink()
        wait_for(lab, target, "away", proc)
        time.sleep(.35)
        link = stack.enter_context(ExitStack())
        assert link.enter_context(delayed(lab, .002)) == addr
        after = wait_for(lab, target, "active", proc)
        assert before["block_id"] == after["block_id"] and before["listen"] == after["listen"]
        exchange(path, alpha)

        # A second client taking over during an outage must prevent the
        # first client from reclaiming the previous agent on reconnect.
        link.close()
        (lab.home / "delayed.sock").unlink()
        wait_for(lab, target, "away", proc)
        other = stack.enter_context(forward(successor, lab, beta.getsockname(), True))
        replaced = wait_for(lab, None, "active", other)
        assert replaced["block_id"] == before["block_id"] and replaced["client"] != after["client"]
        # An idle block retains the initial client_target in its metadata.
        # Actual traffic must use the socket chosen by the new invocation.
        assert replaced["connect"] == target
        assert stack.enter_context(delayed(lab, .002)) == addr
        assert proc.wait(timeout=6) == 0
        exchange(path, beta)
        print(f"Saurus → {Path(server).name} reclaimed the same socket on a network drop "
              f"and respected a replacement from {Path(successor).name}.", flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as home:
        for extra in ([], ["--agent", ""], ["--agent", "socket", "-L", "0:localhost:1"]):
            rejected = subprocess.run(
                [SAURUS, "--autostart=false", "forward", "ssh-agent", *extra],
                env=dict(HOME=home, PATH="/usr/bin:/bin"), capture_output=True, timeout=4)
            assert rejected.returncode == 2, (extra, rejected.stderr)
    for server in (SAURUS, REX):
        for client in (SAURUS, REX):
            check(server, client)
            reconnect(server, client)
