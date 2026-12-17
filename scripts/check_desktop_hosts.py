#!/usr/bin/env python3
"""Exercise Mac workspace host controls on disposable Saurus and Rex servers."""

import json
import socket
import subprocess
import time
from pathlib import Path

from compare import REX, ROOT, SAURUS, endpoint
from check_local_server import bind_home


def check_rex_book():
    with endpoint(REX) as primary, endpoint(SAURUS) as saved, endpoint(REX) as new:
        bind_home(primary.home, saved, primary)
        labs = (primary, saved, new)
        sessions = [json.loads(lab("new", "desk", "--json", "--shell=none", "--",
                                   "/bin/cat"))["session_id"] for lab in labs]
        primary("api", "call", "hosts.put", json.dumps({
            "host": {"label": "Imported", "endpoints": [saved.address]}}))
        env = dict(primary.env, SAURUS_REX_BOOK_LAB=str(primary.home),
                   CFFIXED_USER_HOME=str(primary.home), SAURUS_TEST_SESSION=sessions[-1],
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_TEST_PEER=new.address)
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopRexAddressBook"],
            cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=70,
        )
        print(result.stdout)
        assert result.returncode == 0 and "desktopRexAddressBook() passed" in result.stdout
        final, = json.loads(primary("api", "call", "hosts.list", "{}"))["hosts"]
        assert final["label"] == "Added" and final["endpoints"] == [new.address]
        for lab, session in zip(labs, sessions):
            current, = json.loads(lab("session", "list", "--json"))["sessions"]
            assert current["session_id"] == session
        print("Two windows followed Rex's address book and preserved all three sessions.")


def check_forward_cleanup(server):
    def wait_for_tunnels(count):
        for _ in range(60):
            blocks = json.loads(server("block", "list", "--json"))["blocks"]
            found = {b["block_id"] for b in blocks if b["creator_name"] == "com.superlogical.tunnel"}
            if len(found) == count:
                return found
            time.sleep(0.05)
        raise AssertionError(f"Expected {count} tunnel blocks, found {len(found)}")

    def start(*mappings):
        return subprocess.Popen(
            [SAURUS, "-S", server.address, "--autostart=false", "forward", "new", "-s", "desk", *mappings],
            env=server.env, cwd=server.home, stderr=subprocess.PIPE,
        )

    # The desktop test stopped its forward. The child exits asynchronously.
    wait_for_tunnels(0)
    spec = "127.0.0.1:0:127.0.0.1:9001"
    other = start("-L", spec)
    try:
        existing = wait_for_tunnels(1)
        pair = start("-L", spec, "-R", spec)
        try:
            wait_for_tunnels(3)
        finally:
            pair.terminate()
            assert pair.wait(timeout=5) == 0, pair.stderr.read()
        assert wait_for_tunnels(1) == existing
        with socket.socket() as busy:
            busy.bind(("127.0.0.1", 0))
            busy.listen()
            failed = start("-L", spec, "-L", f"127.0.0.1:{busy.getsockname()[1]}:127.0.0.1:9001")
            assert failed.wait(timeout=5) != 0
            assert b"address already in use" in failed.stderr.read()
            assert wait_for_tunnels(1) == existing and other.poll() is None
    finally:
        other.terminate()
        other.wait(timeout=5)
    wait_for_tunnels(0)


def check():
    with endpoint(SAURUS) as local, endpoint(SAURUS) as lab, endpoint(REX) as studio:
        def session_pid(server):
            sessions = json.loads(server("session", "list", "--json"))["sessions"]
            assert len(sessions) == 1
            (block,) = json.loads(server("block", "list", "--json"))["blocks"]
            return json.loads(
                server("block", "call", "process", "-b", block["block_id"])
            )["child"]["pid"]

        for server in (local, lab, studio):
            server("new", "desk", "--shell=none", "--", "/bin/cat")
        before = [session_pid(server) for server in (local, lab, studio)]
        bad = "unix://" + str(local.home / "unavailable.sock")
        for name, endpoints in [
            ("Lab", [bad, lab.address]),
            ("Studio", [studio.address]),
            ("Unavailable", [bad]),
        ]:
            local("api", "call", "hosts.put",
                  json.dumps({"host": {"label": name, "endpoints": endpoints}}))
        env = dict(local.env, SAURUS_DESKTOP_HOST_LAB="1",
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopHostLifecycle"],
            cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=70,
        )
        print(result.stdout)
        assert result.returncode == 0 and "desktopHostLifecycle() passed" in result.stdout
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            port = free.getsockname()[1]
        sessions = json.loads(studio("session", "list", "--json"))["sessions"]
        alias = studio.home / "Studio One" / "rex.sock"
        alias.parent.mkdir()
        alias.symlink_to(studio.home / "server.sock")
        env.update(SAURUS_TEST_PEER=str(alias), SAURUS_TEST_PORT=str(port),
                   SAURUS_TEST_SESSIONS=",".join(s["session_id"] for s in sessions))
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopRexHostURL"],
            cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=45,
        )
        print(result.stdout)
        assert result.returncode == 0 and "desktopRexHostURL() passed" in result.stdout
        records = json.loads(local("api", "call", "hosts.list", "{}"))["hosts"]
        saved, = [r for r in records if r["label"] == "Rex Test"]
        assert saved["endpoints"] == [str(alias)]
        print("The Mac editor saved a literal socket path and forwarded a port on Rex Server.")
        for server in (lab, studio):
            check_forward_cleanup(server)
        print("Both servers released paired and partially initialized forwards and kept an independent forward.")
        assert before == [session_pid(server) for server in (local, lab, studio)]
        assert not (local.home / "unavailable.sock").exists()
        assert not json.loads(studio("api", "call", "hosts.list", "{}"))["hosts"]
        assert not (local.home / "home.json").exists()
        print("The Mac workspace added, edited and removed a shared host on a Rex home.")
        print("Host order, pause, retry cancellation and fallback reconnect preserved all three PTYs.")


if __name__ == "__main__":
    check_rex_book()
    check()
