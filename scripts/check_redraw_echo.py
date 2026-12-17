"""Measure a Mac key press through a dense truecolor redraw on private PTYs."""

import argparse
from contextlib import ExitStack
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge

PROGRAM = r"""
import os, sys, time, tty

tty.setraw(0)
# Keep generating colors outside the timer. Use distinct RGBs throughout
# the grid and include indexed text and foreground + background groups.
def cell(n):
    rgb = b"%d;%d;%d" % (n % 256, n // 64, 255 - n % 256)
    if n % 5 == 0:
        return b"\x1b[38;5;%dm" % (16 + n % 240)
    if n % 3 == 0:
        return b"\x1b[38;2;" + rgb + b";48;2;38;5;16m"
    return b"\x1b[38;2;" + rgb + b"m"


def frame(key):
    return b"".join(b"\x1b[%d;1H" % (row + 2) + b"".join(
        cell(row * 99 + col) + key for col in range(99)) for row in range(31))


frames = {bytes([k]): frame(bytes([k])) for k in b"asdfhg"}
os.write(1, b"\x1b[?1049h\x1b[2J\x1b[HREADY")
typed = b""
with open(sys.argv[1], "wb", buffering=0) as log:
    while key := os.read(0, 1):
        log.write(b"%.9f %c\n" % (time.monotonic(), key))
        typed += key
        update = b"\x1b[?2026h" + frames[key] + b"\x1b[0m\x1b[HECHO>" + typed + b"\x1b[?2026l"
        while update:
            update = update[os.write(1, update):]
"""


def check(server, configuration):
    with endpoint(server) as lab, delayed(lab, .120) as address:
        log = lab.home / "input"
        lab("new", "redraw", "--shell=none", "--", sys.executable, "-I", "-c", PROGRAM, str(log))
        env = dict(lab.env, SAURUS_REDRAW_ECHO=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(
            ["swift", "test", "-c", configuration, "--skip-build", "--filter", "remoteRedrawEcho"],
            cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        assert result.returncode == 0 and "remoteRedrawEcho() passed" in result.stdout, result.stdout[-1800:]
        typed = "".join(line.split()[1] for line in log.read_text().splitlines())
        assert typed == "asdfhg" * 6, typed
        for line in result.stdout.splitlines():
            if line.startswith("Redraw palette="):
                print(Path(server).name, line, flush=True)


def packaged(server, reference):
    """Compare scripted dispatch into the same redraw job, independent of display sampling."""
    name = "Rex" if reference else "Saurus"
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter))
        local = metered_profile(stack, lab, True, address)
        log = lab.home / "keys"
        job = json.loads(lab("new", "Keys", "--json", "--shell=none", "--",
                             sys.executable, "-I", "-c", PROGRAM, str(log)))
        pane = job["initial_windows"][0]["block_ids"][0]
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))
        wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
        wait_for("pane", lambda: json.loads(lab("block", "call", "size", "-b", pane)).get("cell_width_px"))
        send, _ = stack.enter_context(bridge([SAURUS, "-S", lab.address, "--autostart=false"],
                                             local.env, raw=True))
        expected = ""
        for force in ("false", "true"):
            lab("-C", client, "do", "client.setting.terminal.colors.palette", "value=" + force)
            time.sleep(.35)
            starts = []
            for letter in "asdfhgasdfhg":
                expected += letter
                starts.append(time.monotonic())
                send("client.perform", client_id=client, action="pane.send_key", args={"key": letter})
            wait_for("all keys", lambda: len(log.read_text().splitlines()) >= len(expected))
            wait_for("last redraw", lambda: "ECHO>" + expected in lab("capture", "-b", pane, "--trim"))
            rows = [line.split() for line in log.read_text().splitlines()]
            assert expected == "".join(k for _, k in rows), rows
            elapsed = [(float(t) - start) * 1000 for (t, _), start in zip(rows[-len(starts):], starts)]
            print(f"{name} on {Path(server).name}, palette={force}, "
                  f"scripted key to PTY median {median(elapsed):.1f} ms", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-c", "--configuration", default="release", choices=["debug", "release"])
    parser.add_argument("--packaged", action="store_true", help="also compare both Mac apps on each server")
    args = parser.parse_args()
    for executable in (REX, SAURUS):
        check(executable, args.configuration)
        if args.packaged:
            for reference in (True, False):
                packaged(executable, reference)
