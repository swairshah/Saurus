"""Time large terminal history frames on the Mac reader and check the next keystroke."""

import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
from pathlib import Path
import subprocess
import sys
import threading
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge


HISTORY = r"""
import os, sys, time, tty

tty.setraw(0)
for i in range(int(sys.argv[1])):
    os.write(1, ("%06d " % i + "0123456789abcdef" * 4 + "\r\n").encode())
os.write(1, b"LASTLOG>")
while key := os.read(0, 1):
    if len(sys.argv) == 3:
        with open(sys.argv[2], "ab", buffering=0) as log:
            log.write(("%f " % time.monotonic()).encode() + key + b"\n")
    os.write(1, key)
"""


def create_history(lab, name, count=20000):
    job = json.loads(lab("new", name, "--shell=none", "--json", "--",
                         sys.executable, "-I", "-c", HISTORY, str(count)))
    bid = job["initial_windows"][0]["block_ids"][0]
    wait_for("history generation", lambda: "LASTLOG>" in lab("capture", "-b", bid, "--trim"), 15)
    return job["session_id"], bid


def viewport(env, address):
    proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "largeHistoryViewport"],
                          env=dict(env, SAURUS_HISTORY_VIEW=address), cwd=ROOT, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    assert proc.returncode == 0 and "largeHistoryViewport() passed" in proc.stdout, proc.stdout[-1400:]
    return next(line for line in proc.stdout.splitlines() if line.startswith("History viewport"))


def local_view(helper, switch):
    # Use a fresh PTY for each viewer. An earlier mount can change both
    # the initial grid and the number of history rows in the next replay.
    with endpoint(REX) as lab:
        sid, bid = create_history(lab, "History")
        lab("send", "-b", bid, "X")
        wait_for("history marker", lambda: "LASTLOG>X" in lab("capture", "-b", bid, "--trim"))
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(helper).resolve()))
        if switch:
            lab("new", "Source", "--shell=none", "--", "/bin/sh", "-c", "printf 'SOURCE>'; exec /bin/cat")
            env["SAURUS_HISTORY_SWITCH"] = sid
        print(helper, "switch" if switch else "initial", viewport(env, lab.address), flush=True)


def check(server, count):
    with endpoint(server) as lab:
        _, bid = create_history(lab, "History", count)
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
            print(viewport(env, address), flush=True)


def selection():
    """A first visit can read history before any viewport has been submitted."""
    reads = Meter()
    connections = []
    with endpoint(REX) as lab, delayed(lab, 0, meter=reads, connections=connections) as address:
        def grid(bid):
            size = json.loads(lab("block", "call", "size", "-b", bid))
            return size.get("owner"), size["columns"], size["rows"]

        _, abandoned = create_history(lab, "Abandoned")
        sid, target = create_history(lab, "Selected")
        before = [grid(bid) for bid in (abandoned, target)]
        assert not any(size[0] for size in before)
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            until(lambda m: m["type"] == "state")
            for bid in (abandoned, target):
                seen = reads.data()[1]
                send("saurus.prepare_tab", block_id=bid)
                wait_for("large history did not start before layout", lambda: reads.data()[1] - seen > 1024**2, 2)
            wait_for("abandoned display still connected", lambda: len(reads.data()[0]) == 1, 2)
            assert before == [grid(bid) for bid in (abandoned, target)]
            lab("send", "-b", target, "Z")
            wait_for("output during layout", lambda: "LASTLOG>Z" in lab("capture", "-b", target, "--trim"))
            size = dict(cols=94, rows=32, cell_width_px=9, cell_height_px=18)
            send("saurus.watch", blocks=[target], visible_blocks=[target], prefetch_session_id=sid,
                 sizes={target: size}, interactive=target)
            send("block.method", block_id=target, method="write", args={"data": "Q"})
            output = b""
            while b"Q" not in output:
                msg = until(lambda m: m["type"] in ("replay", "output"))
                assert msg["block_id"] == target and (msg["type"] == "replay") == (not output)
                output += b64decode(msg["data"])
            assert output.count(b"000000 0123456789abcdef") == 1
            assert output.count(b"LASTLOG>") == output.count(b"Z") == output.count(b"Q") == 1
            assert output.index(b"LASTLOG>") < output.index(b"Z") < output.index(b"Q")
            assert grid(abandoned) == before[0] and grid(target)[0] and grid(target)[1:] == (94, 32)
            assert len(connections) == 3, connections
            print("Rex Server handed off the selected stream once, preserved in-flight output and left the other grid alone.")


class HistoryMeter(Meter):
    """Timestamp both thresholds in the relay, independent of polling delays."""
    start_bytes = None

    def begin(self):
        with self.lock:
            self.start_bytes = self.data_bytes
            self.first = threading.Event()
            self.bulk = threading.Event()

    def record(self, client, size):
        super().record(client, size)
        with self.lock:
            if self.start_bytes is None:
                return
            count = self.data_bytes - self.start_bytes
            if count >= 100 * 1024 and not self.first.is_set():
                self.first_at = time.monotonic()
                self.first.set()
            if count >= 1024**2:
                self.bulk_at = time.monotonic()
                self.bulk.set()
                self.start_bytes = None


def packaged(reference, rtt_ms=0):
    """Use the same action queue and actual history delivery on each Mac app."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = HistoryMeter()
        address = stack.enter_context(delayed(lab, rtt_ms / 1000, meter=meter))
        local = metered_profile(stack, lab, primary=True, address=address)
        sessions = []
        for i in range(4):
            path = lab.home / f"received-{i}"
            path.touch()
            created = json.loads(lab("new", f"Log{i}", "--shell=none", "--json", "--",
                                     sys.executable, "-I", "-c", HISTORY, "20000", str(path)))
            sessions.append((created["session_id"], created["initial_windows"][0]["block_ids"][0], path))
        for _, bid, _ in sessions:
            wait_for("history generation", lambda: "LASTLOG>" in lab("capture", "-b", bid, "--trim"), 20)
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))

        def owner(bid):
            return json.loads(lab("block", "call", "size", "-b", bid)).get("owner")

        first = wait_for("active terminal", lambda: next((s for s in sessions if owner(s[1]) == client), None), 15)
        sessions.remove(first)
        send, _ = stack.enter_context(bridge([SAURUS, "-S", lab.address, "--autostart=false"], local.env, raw=True))
        time.sleep(1.6)
        for key, (sid, bid, path) in zip("abc", sessions):
            assert not owner(bid)
            meter.begin()
            start = time.monotonic()
            select = send.start("client.perform", client_id=client, action="session.select",
                                args={"session_id": sid})
            # Anchor the key to the start of actual transfer, independent of
            # when each app acknowledges the selection.
            assert meter.first.wait(5), "missing terminal history"
            time.sleep(.055)
            typed = time.monotonic()
            send("client.perform", client_id=client, action="pane.send_key", args={"key": key})
            send.finish(select)
            wait_for("missing input", lambda: path.stat().st_size)
            received, actual = path.read_text().split()
            assert actual == key and owner(bid) == client
            assert meter.bulk.wait(5), "missing first MiB of scrollback"
            print("Rex" if reference else "Saurus", key, f"at {rtt_ms} ms RTT,",
                  f"selection to first 100 KiB {(meter.first_at - start) * 1000:.1f} ms, "
                  f"first MiB {(meter.bulk_at - start) * 1000:.1f} ms, "
                  f"scripted key to PTY {(float(received) - typed) * 1000:.1f} ms", flush=True)
            time.sleep(.15)
        assert not first[2].read_bytes()
        for key, (_, _, path) in zip("abc", sessions):
            assert path.read_text().split()[1:] == [key]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=1)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--desktop", action="store_true", help="compare packaged Saurus and Rex on Rex Server")
    mode.add_argument("--local-view", action="store_true", help="time the native Ghostty view on a local Rex Server")
    parser.add_argument("--baseline", help="older Saurus helper to alternate with --local-view")
    parser.add_argument("--rtt-ms", type=int, default=0, help="round-trip delay for the packaged clients")
    args = parser.parse_args()
    if args.rtt_ms < 0 or (args.rtt_ms and not args.desktop):
        parser.error("--rtt-ms needs --desktop and a nonnegative delay")
    if args.baseline and not args.local_view:
        parser.error("--baseline needs --local-view")
    for _ in range(args.repeat):
        if args.local_view:
            for switch in (False, True):
                if args.baseline:
                    local_view(args.baseline, switch)
                local_view(SAURUS, switch)
            continue
        if args.desktop:
            packaged(False, args.rtt_ms)
            packaged(True, args.rtt_ms)
            continue
        selection()
        for executable in (REX, SAURUS):
            for lines in (8000, 20000):
                check(executable, lines)
