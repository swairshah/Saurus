"""Drive a mounted Ghostty view against private Rex and Saurus servers."""
from pathlib import Path
import json
import os
import subprocess
import sys

from check_remote_latency import delayed
from compare import endpoint, REX, ROOT, SAURUS
from reverse import bridge

PROGRAM = r"""
import os, tty
tty.setraw(0)
assert os.read(0, 1) == b"a"
os.write(1, b"\x1b[2J\x1b[HABCDEFGH\r\n"
            b"\x1b]8;;https://example.org/hello\x1b\\click here\x1b]8;;\x1b\\")
assert os.read(0, 1) == b"b"
os.write(1, b"\x1b[?1000h\x1b[?1006h")
with open("mouse.bytes", "wb", buffering=0) as f:
    while True:
        data = os.read(0, 4096)
        if not data:
            break
        if data == b"s":
            os.write(1, b"\x1b[2J\x1b[3J\x1b[H")
            for i in range(64):
                row = b"Row %03d" % i
                if i == 1:
                    row = b"\x1b]8;;https://example.org/history\x1b\\" + row + b"\x1b]8;;\x1b\\"
                os.write(1, row + b"\r\n")
            os.write(1, b"\x1b[999;999HZ")
            continue
        f.write(data)
        if b"m" in data:
            os.write(1, b"\x1b[?1000l\x1b[?1006l\r\ncaptured")
"""


def check(server, rtt, *, legacy=False):
    ranges = server != REX and not legacy
    with endpoint(server) as lab, delayed(lab, rtt) as address:
        created = json.loads(lab("new", "mouse", "--json", "-c", str(lab.home), "--shell=none",
                                 "--", sys.executable, "-c", PROGRAM))
        sid = created["session_id"]
        bid = created["initial_windows"][0]["block_ids"][0]
        lab("window", "new", "other", "-s", sid, "--shell=none", "--", "/bin/cat")
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, until):
            send("session.attach", session_id=sid)
            env = dict(lab.env, SAURUS_MOUSE_ADDRESS=address, SAURUS_MOUSE_BLOCK=bid,
                       SAURUS_MOUSE_RANGES="1" if ranges else "0",
                       SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
            run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopMouseReports"],
                                 text=True, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, timeout=60)
            assert run.returncode == 0 and "desktopMouseReports() passed" in run.stdout, run.stdout[-1800:]
            barrier = send.start("session.list")
            events = []
            while True:
                msg = until(lambda _: True)
                if msg.get("id") == barrier:
                    break
                outer = msg.get("payload", {}).get("payload", {})
                event = outer.get("event", {}).get("payload", {})
                if event.get("name") in ("selection_copied", "url_clicked"):
                    assert outer["session_id"] == sid and event["block_id"] == bid
                    events.append((event["name"], event["payload"]))
            expected = [
                ("selection_copied", {"text":"ABCDE", "bytes":5}),
                ("url_clicked", {"url":"https://example.org/hello"}),
            ]
            if ranges:
                def selected(text):
                    return "selection_copied", {"text": text, "bytes": len(text.encode())}
                expected.extend([
                    selected("000\n001\n002"),
                    ("url_clicked", {"url": "https://example.org/history"}),
                    selected("Row 003"),
                    selected("\n".join("Row %03d" % i for i in range(4, 10))),
                    selected("\n".join("Row %03d" % i for i in range(11, 29))[1:-1]),
                    selected("Z"),
                ])
            assert events == expected, (events, expected)
            data = (lab.home / "mouse.bytes").read_bytes()
            assert data == b"\x1b[<0;4;1M\x1b[<0;4;1m", data
            print(f"Ghostty on {Path(server).name} at {rtt * 1000:g} ms RTT sent {len(events)} events and one captured click.")


if __name__ == "__main__":
    for exe in (REX, SAURUS):
        check(exe, .085)
    if portable := os.environ.get("SAURUS_PORTABLE"):
        check(portable, .085)
    if legacy := os.environ.get("SAURUS_PREVIOUS_CLI"):
        check(legacy, .085, legacy=True)
