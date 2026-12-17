"""Type into a previously unopened Rex session over a simulated 120 ms round trip."""
import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
from pathlib import Path
import sys
import threading
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import endpoint, REX, SAURUS
from reverse import bridge


# The PTY and driver share a monotonic clock on this Mac. Record dimensions at
# the read itself. Checking the final grid alone misses an early key on 80x24.
RECORDER = r"""
import os, sys, time, tty
tty.setraw(0)
with open(sys.argv[1], "ab", buffering=0) as log:
    os.write(1, b"ready>")
    while True:
        key = os.read(0, 1)
        if not key:
            break
        cols, rows = os.get_terminal_size(0)
        log.write(("%f %d %d " % (time.monotonic(), cols, rows)).encode() + key + b"\n")
        os.write(1, key)
"""


def job(lab, name, split=None):
    args = ("split", "-b", split, "--split", "right") if split else ("new", name)
    path = lab.home / name
    result = json.loads(lab(*args, "--json", "--shell=none", "--",
                            sys.executable, "-I", "-u", "-c", RECORDER, str(path)))
    window = result if split else result["initial_windows"][0]
    wait_for("PTY did not start", path.exists)
    return result.get("session_id"), window["block_ids"][0], path


def check_log(path, expected, grid=None):
    rows = [line.split() for line in path.read_text().splitlines()]
    assert "".join(row[3] for row in rows) == expected, rows
    if grid:
        assert all((int(row[1]), int(row[2])) == grid for row in rows), (rows, grid)
    return float(rows[0][0])


def trial(helper, *, split, hold):
    gate = threading.Event()
    gate.set()
    with endpoint(REX) as lab, delayed(lab, .120, reply_gate=gate) as address:
        sid, first, log = job(lab, "Cold")
        panes = {first: (log, "A0!")}
        if split:
            _, second, log = job(lab, "Right", first)
            panes[second] = log, "B1!"
        previous, old, old_log = job(lab, "Previous")

        def grid(i):
            return dict(cols=84+i, rows=30+i, cell_width_px=9, cell_height_px=18)

        def owner(bid):
            return json.loads(lab("block", "call", "size", "-b", bid)).get("owner")

        with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", prepare_selected=True, preferred_session_id=previous)
            until(lambda m: m["type"] == "state")
            send("saurus.watch", blocks=[old], visible_blocks=[old], prefetch_session_id=previous,
                 sizes={old: grid(4)}, interactive=old)
            until(lambda m: m["type"] == "replay" and m["block_id"] == old)
            original = owner(old)
            assert original and not any(map(owner, panes))
            send("saurus.prepare_tab", block_id=next(reversed(panes)))
            # Hold the existing control socket too. Acknowledgements and
            # terminal frames cannot be used as a prerequisite for input.
            if hold:
                gate.clear()
            try:
                start = time.monotonic()
                watch = send.start("saurus.watch", blocks=list(panes) + ([] if split else [old]),
                                   visible_blocks=list(panes), prefetch_session_id=sid,
                                   sizes={bid: grid(i) for i, bid in enumerate(panes)},
                                   interactive=next(reversed(panes)))
                keys = [send.start("block.method", method="write", block_id=bid,
                                   creator_name="com.superlogical.terminal", args={"data": text[i]})
                        for i in range(3) for bid, (_, text) in panes.items()]
                if hold:
                    wait_for("keys blocked on mount replies", lambda: all(
                        path.read_bytes().count(b"\n") >= len(text) for path, text in panes.values()), seconds=2)
            finally:
                gate.set()
            received = {bid: b"" for bid in panes}
            while not all(text.encode() in received[bid] for bid, (_, text) in panes.items()):
                msg = until(lambda m: m["type"] in ("replay", "output") and m["block_id"] in panes)
                received[msg["block_id"]] += b64decode(msg["data"])
            echo = round(1000 * (time.monotonic() - start))
            send.finish(watch)
            for key in keys:
                assert send.finish(key)["bytes_written"] == 1
            times = []
            for i, (bid, (path, text)) in enumerate(panes.items()):
                first_key = check_log(path, text, (84+i, 30+i))
                times.append(round(1000 * (first_key - start)))
                assert b"ready>" in received[bid] and received[bid].count(text.encode()) == 1, received[bid][-100:]
                assert owner(bid) == original
            assert not old_log.read_bytes()
            if split:
                assert not owner(old)
            else:
                assert owner(old) == original
            print(f"{Path(helper).name} {len(panes)} pane(s), held replies={hold}, "
                  f"first key per PTY {times} ms, all echoes at helper {echo} ms", flush=True)


def packaged(reference):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter))
        local = metered_profile(stack, lab, reference, address)
        sessions = [job(lab, f"Tab{i}") for i in range(5)]
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))

        def attached():
            clients = json.loads(lab("client", "ls", "--json"))["clients"]
            return any({s[0] for s in sessions}.issubset(c.get("session_ids") or []) for c in clients)

        wait_for("Mac did not attach", attached)
        # Rex receives automation on the metered primary. Saurus receives it
        # locally and connects to a saved host. Do not compare their timings.
        address = lab.address if reference else local.address
        send, _ = stack.enter_context(bridge([SAURUS, "-S", address, "--autostart=false"], local.env, raw=True))

        def action(name, **args):
            send("client.perform", client_id=client, action=name, args=args)

        def size(bid):
            return json.loads(lab("block", "call", "size", "-b", bid))

        time.sleep(.65)
        initial = next((s for s in sessions if size(s[1]).get("owner")), sessions[0])
        sessions.remove(initial)
        action("session.select", session_id=initial[0])
        wait_for("first terminal", lambda: size(initial[1]).get("owner"))
        time.sleep(.5)
        starts = []
        for key, (sid, bid, path) in zip("abcd", sessions):
            assert not size(bid).get("owner")
            action("session.select", session_id=sid)
            time.sleep(.070)
            starts.append(time.monotonic())
            action("pane.send_key", key=key)
            wait_for("key missing on new tab", lambda: path.read_bytes())
            wait_for("grid unclaimed", lambda: size(bid).get("owner"))
            time.sleep(.5)
        assert not initial[2].read_bytes()
        times = []
        for key, start, (_, bid, path) in zip("abcd", starts, sessions):
            final = size(bid)
            grid = None if reference else (final["columns"], final["rows"])
            first_key = check_log(path, key, grid)
            times.append(round(1000 * (first_key - start)))
        print("Rex received each key once." if reference else f"Saurus scripted key to PTY {times} ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="alternate timing runs with an older Saurus helper")
    parser.add_argument("--packaged", action="store_true", help="also run an isolated Saurus.app")
    parser.add_argument("--reference", action="store_true", help="also check delivery with an isolated Rex.app")
    args = parser.parse_args()
    for split in (False, True):
        trial(SAURUS, split=split, hold=True)
        if args.baseline:
            for _ in range(3):
                for helper in (args.baseline, SAURUS):
                    trial(helper, split=split, hold=False)
    if args.packaged:
        packaged(False)
    if args.reference:
        packaged(True)
