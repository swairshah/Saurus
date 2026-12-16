"""Check forward open and share against private servers with loopback-only fixtures."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import sys
import time
from urllib.parse import urlsplit

from compare import REX, ROOT, SAURUS, endpoint


def listing(lab):
    return json.loads(lab("forward", "ls", "-A", "--json"))["forwards"]


def wait_until(condition):
    for _ in range(120):
        if result := condition():
            return result
        time.sleep(.035)
    raise AssertionError("condition did not become true")


@contextmanager
def forward(cmd, lab, env, *args):
    p = subprocess.Popen([*cmd, "forward", *args], cwd=lab.home, env=env,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
    try:
        assert select.select([p.stdout], [], [], 9)[0], "forward did not announce a listener"
        line = p.stdout.readline().decode().strip()
        if not line:
            raise AssertionError((args, p.poll(), p.communicate(timeout=4)[1][:440]))
        row, = wait_until(lambda: listing(lab))
        url = urlsplit(line if "://" in line else "//" + line)
        assert url.hostname == "localhost" and url.port and row["listen"] == f"127.0.0.1:{url.port}", (url, row)
        yield line, url.port, row
    finally:
        if p.poll() is None:
            p.send_signal(signal.SIGINT)
        try:
            p.wait(timeout=6)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
            raise
    assert p.returncode == 0, p.communicate()[1][:360]
    wait_until(lambda: not listing(lab))


def exercise(cmd, lab, env, browser=False):
    with socket.socket() as dest:
        dest.bind(("127.0.0.1", 0))
        dest.listen()
        dest.settimeout(6)
        target = dest.getsockname()[1]
        suffix = "/a%2Fb/?x=a%20b&y=1#part"
        for mode in ("open", "share"):
            options = ["--url-only"] if mode == "open" else []
            for raw in (str(target), f"http://127.0.0.1:{target}{suffix}"):
                with forward(cmd, lab, env, mode, *options, raw, "-s", "site") as (line, port, row):
                    expected = f"localhost:{port}"
                    if raw != str(target) or mode == "open":
                        expected = "http://" + expected
                    if raw != str(target):
                        expected += suffix
                    assert line == expected, (expected, line)
                    assert row["direction"] == ("local" if mode == "open" else "remote")
                    assert row["connect"].endswith(":" + str(target))
                    assert suffix not in json.dumps(row)
                    with socket.create_connection(("127.0.0.1", port), timeout=6) as client:
                        client.sendall(b"ping")
                        with dest.accept()[0] as server:
                            server.settimeout(5)
                            assert server.recv(4, socket.MSG_WAITALL) == b"ping"
                            server.sendall(b"pong")
                            assert client.recv(4, socket.MSG_WAITALL) == b"pong"
        if browser:
            # Test BROWSER without launching a real app, including quoted
            # arguments, %s substitution and a failed first choice.
            marker = lab.home / "opened"
            script = lab.home / "browser stub"
            script.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$CAPTURE_BROWSER"\n')
            script.chmod(0o700)
            env = dict(env, CAPTURE_BROWSER=str(marker),
                       BROWSER=f'/usr/bin/false:"{script}" "tab one" --url=%s:/usr/bin/true')
            with socket.socket() as reserve:
                reserve.bind(("127.0.0.1", 0))
                chosen = reserve.getsockname()[1]
            with forward(cmd, lab, env, "open", f"http://localhost:{target}{suffix}",
                         "-p", str(chosen), "--bind", "127.0.0.1", "-s", "site") as (line, port, row):
                assert port == chosen
                wait_until(lambda: marker.exists() and marker.stat().st_size)
                assert marker.read_text().splitlines() == ["tab one", "--url=" + line]
                lab("forward", "close", "-s", "site", row["block_id"])
                wait_until(lambda: not listing(lab))


LISTENER = """
import socket,sys,time
from pathlib import Path
socks=[]
for _ in range(int(sys.argv[2])):
    s=socket.socket()
    s.bind(('127.0.0.1',0))
    s.listen()
    socks.append(s)
Path(sys.argv[1]).write_text(' '.join(str(s.getsockname()[1]) for s in socks))
while len(socks)==1:
    with socks[0].accept()[0] as client:
        client.sendall(b'block-ok')
time.sleep(120)
"""


def listener(lab, count, label, child=False):
    path = lab.home / label
    args = [sys.executable, "-c", LISTENER, str(path), str(count)]
    if child:
        args = ["/bin/sh", "-c", '"$@" & wait', 'fixture', *args]
    result = json.loads(lab("new", label, "--json", "--shell=none", "--", *args))
    block = result["initial_windows"][0]["block_ids"][0]
    lab("block", "rename", block, label)
    wait_until(path.exists)
    return block, result['session_id'], path.read_text().split()


def check(server):
    with endpoint(server) as lab:
        blank, _, _ = listener(lab, 0, "blank")
        single, sid, ports = listener(lab, 1, "site")
        multiple, _, choices = listener(lab, 2, "several")
        nested, child_sid, children = listener(lab, 1, "child", child=True)
        def ready():
            view = json.loads(lab("block", "call", "ports", "-b", nested))
            return [str(p["port"]) for p in view["ports"]] == children
        wait_until(ready)
        for client in (SAURUS, REX):
            cmd = [client, "-S", lab.address, "--autostart=false"]
            exercise(cmd, lab, lab.env, browser=client == SAURUS)
            for target in (single, "site", nested):
                expected_sid, expected_port = (child_sid, children[0]) if target == nested else (sid, ports[0])
                with forward(cmd, lab, lab.env, "open", "--url-only", target) as (url, port, row):
                    assert row["session_id"] == expected_sid and row["connect"] == "127.0.0.1:" + expected_port
                    with socket.create_connection(("127.0.0.1", port), timeout=5) as conn:
                        assert conn.recv(8, socket.MSG_WAITALL) == b"block-ok"
            for target, extra, code in [(blank, [], 1), (multiple, [], 1), ("site", ["-s","blank"], 3),
                                        ("unknown://localhost", [], 2)]:
                rejected = subprocess.run([*cmd, "forward", "open", "--url-only", target, *extra],
                                          cwd=lab.home, env=lab.env, capture_output=True, timeout=6)
                assert rejected.returncode == code and not listing(lab), (target, rejected)
                if target == multiple:
                    assert all(p in rejected.stderr.decode() for p in choices), rejected
            print(f"{Path(client).name} → {Path(server).name} passed URL rewriting, both transfer directions, "
                  "block IDs and labels, session scope, close, interrupt and ambiguous port checks.", flush=True)

        if os.getenv("SAURUS_TEST_DESKTOP_FORWARD") == "1":
            env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                       SAURUS_FORWARD_ADDRESS=lab.address, SAURUS_FORWARD_SESSION=sid,
                       SAURUS_FORWARD_PORT=ports[0])
            subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopForwardURLs"],
                           cwd=ROOT, env=env, check=True, timeout=35)
            wait_until(lambda: not listing(lab))


if __name__ == "__main__":
    for server in (SAURUS, REX):
        check(server)
