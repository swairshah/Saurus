"""Time large terminal history frames on the Mac reader and check the next keystroke."""

import argparse
from base64 import b64decode
import json
from pathlib import Path
import subprocess
import sys
import time

from check_remote_latency import delayed
from check_rex_desktop import wait_for
from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge


HISTORY = r"""
import os, sys, tty

tty.setraw(0)
for i in range(int(sys.argv[1])):
    os.write(1, ("%06d " % i + "0123456789abcdef" * 4 + "\r\n").encode())
os.write(1, b"LASTLOG>")
while key := os.read(0, 1):
    os.write(1, key)
"""


def check(server, count):
    with endpoint(server) as lab:
        job = json.loads(lab("new", "History", "--shell=none", "--json", "--",
                             sys.executable, "-I", "-c", HISTORY, str(count)))
        bid = job["initial_windows"][0]["block_ids"][0]
        wait_for("history generation", lambda: "LASTLOG>" in lab("capture", "-b", bid, "--trim"), 15)
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (send, wait):
            send("saurus.subscribe")
            wait(lambda m: m["type"] == "state")
            start = time.monotonic()
            send("saurus.watch", blocks=[bid])
            msg = wait(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            elapsed = time.monotonic() - start
            assert b"LASTLOG>" in b64decode(msg["data"])
        env = dict(lab.env, SAURUS_LARGE_HISTORY=lab.address, SAURUS_HISTORY_BLOCK=bid,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "largeTerminalHistory"],
                              env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=90)
        assert proc.returncode == 0 and "largeTerminalHistory() passed" in proc.stdout, proc.stdout[-1400:]
        frame = next(line for line in proc.stdout.splitlines() if line.startswith("History frame"))
        print(f"{Path(server).name} {count} rows, direct {elapsed * 1000:.1f} ms, Mac {frame}", flush=True)
        with delayed(lab, .120) as address:
            proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "largeHistoryViewport"],
                                  env=dict(env, SAURUS_HISTORY_VIEW=address), cwd=ROOT, text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            assert proc.returncode == 0 and "largeHistoryViewport() passed" in proc.stdout, proc.stdout[-1400:]
            print(next(line for line in proc.stdout.splitlines() if line.startswith("History viewport")), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=1)
    args = parser.parse_args()
    for _ in range(args.repeat):
        for executable in (REX, SAURUS):
            for lines in (8000, 20000):
                check(executable, lines)
