"""Type while opening and revisiting Rex sessions over a simulated 120 ms round trip."""
import argparse
from base64 import b64decode
from contextlib import ExitStack, contextmanager
import json
from pathlib import Path
import subprocess
import sys
import threading
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import endpoint, REX, ROOT, SAURUS
from reverse import bridge


# The PTY and driver share a monotonic clock on this Mac. Record dimensions at
# the read itself. Checking the final grid alone misses an early key on 80x24.
RECORDER = r"""
import os, select, sys, time, tty
tty.setraw(0)
with open(sys.argv[1], "ab", buffering=0) as log:
    redraw = sys.argv[2] == "redraw"
    if redraw or sys.argv[2] == "alternate":
        os.write(1, b"\x1b[?1049h\x1b[H")
    if sys.argv[2] != "quiet":
        os.write(1, b"ready>")
    frame = 0
    while True:
        if redraw and not select.select([0], [], [], .04)[0]:
            frame += 1
            os.write(1, b"\x1b7\x1b[2;1H\x1b[2Kframe %d\x1b8" % frame)
            continue
        key = os.read(0, 1)
        if not key:
            break
        cols, rows = os.get_terminal_size(0)
        log.write(("%f %d %d " % (time.monotonic(), cols, rows)).encode() + key + b"\n")
        if sys.argv[2] != "quiet":
            os.write(1, key)
"""


def job(lab, name, split=None, *, screen="primary"):
    args = ("split", "-b", split, "--split", "right") if split else ("new", name)
    path = lab.home / name
    result = json.loads(lab(*args, "--json", "--shell=none", "--",
                            sys.executable, "-I", "-u", "-c", RECORDER, str(path), screen))
    window = result if split else result["initial_windows"][0]
    wait_for("PTY did not start", path.exists)
    return result.get("session_id"), window["block_ids"][0], path


def check_log(path, expected, grid=None):
    rows = [line.split() for line in path.read_text().splitlines()]
    assert "".join(row[3] for row in rows) == expected, rows
    if grid:
        assert all((int(row[1]), int(row[2])) == grid for row in rows), (rows, grid)
    return [float(row[0]) for row in rows]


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
                first_key = check_log(path, text, (84+i, 30+i))[0]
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


def resume(helper, *, hold):
    """AppKit sends a second watch for keyboard focus after restoring a retained view."""
    gate = threading.Event()
    gate.set()
    with endpoint(REX) as lab, delayed(lab, .120, reply_gate=gate) as address:
        tabs = [job(lab, name, screen="alternate") for name in ("First", "Second")]
        ids = [bid for _, bid, _ in tabs]
        grid = dict(cols=87, rows=31, cell_width_px=9, cell_height_px=18)
        with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            for i, (sid, bid, _) in enumerate(tabs):
                send("saurus.watch", blocks=ids[:i+1], visible_blocks=[bid],
                     prefetch_session_id=sid, interactive=bid, sizes={bid: grid})
                until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            send("saurus.state")
            times = []
            expected = ["", ""]
            for i, char in enumerate("abcd"):
                sid, bid, path = tabs[i % 2]
                expected[i % 2] += char
                text = expected[i % 2]
                send("saurus.prepare_tab", block_id=bid)
                watch = dict(blocks=ids, visible_blocks=[bid], prefetch_session_id=sid, notify_paused=True)
                if hold:
                    gate.clear()
                try:
                    start = time.monotonic()
                    mount = send.start("saurus.watch", **watch)
                    focus = send.start("saurus.watch", **watch, interactive=bid)
                    key = send.start("block.method", method="write", block_id=bid, args={"data": char})
                    if hold:
                        wait_for("key blocked on reactivation", lambda: path.read_bytes().count(b"\n") >= len(text),
                                 seconds=2)
                finally:
                    gate.set()
                # A late echo can follow the cursor restore at the end of
                # the snapshot. Only the first row belongs to the prompt.
                output = b""
                while len(output) < len(text):
                    msg = until(lambda m: m["type"] in ("replay", "output") and m["block_id"] == bid)
                    data = b64decode(msg["data"])
                    if msg["type"] == "replay":
                        assert b"ready>" in data
                        data = data.split(b"ready>", 1)[1].split(b"\r", 1)[0].split(b"\x1b", 1)[0]
                    output += data
                echo = time.monotonic()
                assert output == text.encode(), output
                assert send.finish(key)["bytes_written"] == 1
                send.finish(mount)
                send.finish(focus)
                received = check_log(path, text, (87, 31))[-1]
                times.append(tuple(round(1000 * (t - start)) for t in (received, echo)))
            print(f"{Path(helper).name} resumed alternate screen, held replies={hold}, "
                  f"(key at PTY, echo at helper) ms {times}", flush=True)


def rapid(helper, *, hold, interval=.060, shared=False):
    """Switch before each prior display opens, typing once in each measured pane."""
    gate = threading.Event()
    gate.set()
    meter = Meter()
    with endpoint(REX) as lab, delayed(lab, .120, reply_gate=gate, meter=meter) as address:
        tabs = [job(lab, f"Tab{i}", screen="alternate") for i in range(4)]
        ids = [bid for _, bid, _ in tabs]
        with ExitStack() as stack:
            send, until = stack.enter_context(bridge([helper, "-S", address, "--autostart=false"], lab.env))
            send("saurus.subscribe", label="Rapid returns")
            for i, (sid, bid, _) in enumerate(tabs):
                grid = dict(cols=84+i, rows=30+i, cell_width_px=9, cell_height_px=18)
                send("saurus.watch", blocks=ids[:i+1], visible_blocks=[bid],
                     prefetch_session_id=sid, interactive=bid, sizes={bid: grid})
                until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            send("saurus.state")
            requests, typed = [], []
            if shared:
                # Force a grid change on every return. The first input must
                # follow the claim even while all desktop replies are held.
                peer, _ = stack.enter_context(bridge(
                    [helper, "-S", lab.address, "--autostart=false"], lab.env, raw=True))
                for sid, bid, _ in tabs[:-1]:
                    other = peer("session.attach", session_id=sid)["client_id"]
                    peer("block.method", method="resize", block_id=bid, session_id=sid,
                         args=dict(columns=141, rows=43, cell_width_px=9, cell_height_px=18))
                    peer("session.own_block", session_id=sid, block_ids=[bid], mode="take")
                    size = peer("block.method", method="size", block_id=bid, session_id=sid, args={})
                    assert (size["owner"], size["columns"], size["rows"]) == (other, 141, 43)
            if hold:
                controller, _ = stack.enter_context(bridge(
                    [helper, "-S", lab.address, "--autostart=false"], lab.env, raw=True))
                clients = controller("client.list")["clients"]
                target = next(c["client_id"] for c in clients if c["info"].get("label") == "Rapid returns")
                action = controller.start("client.perform", client_id=target, action="session.select",
                                          args={"session_id": tabs[-2][0]}, timeout_ms=3000)
                event = until(lambda m: m["type"] == "event" and
                              m["payload"]["type"] == "client_perform_requested")
                call_id = event["payload"]["payload"]["call_id"]
                gate.clear()
                if shared:
                    # Allow the bridge's 16 ms event timer to request the
                    # updated session views while the return path is shut.
                    time.sleep(.05)
            try:
                for i, (sid, bid, _) in enumerate(tabs[:-1]):
                    watch = dict(blocks=ids, visible_blocks=[bid], prefetch_session_id=sid, notify_paused=True)
                    requests.append(send.start("saurus.prepare_tab", block_id=bid))
                    claim = {"take_blocks": [bid]} if shared else {}
                    requests.append(send.start("saurus.watch", **watch, **claim))
                    requests.append(send.start("saurus.watch", **watch, interactive=bid))
                    typed.append(time.monotonic())
                    if hold and i == 1:
                        requests.append(send.start("block.method", method="input", block_id=bid,
                                                   args={"parts": [{"key": str(i)}]}))
                    else:
                        requests.append(send.start("block.method", method="write", block_id=bid,
                                                   args={"data": str(i)}))
                    if i < 2:
                        time.sleep(interval)
                if hold:
                    # A script can submit its next action as soon as the app
                    # replies, even though the final display is still blocked.
                    reply_id = send.start("client.reply", call_id=call_id, result=None)
                    assert controller.finish(action)["performed_by"] == target
                    wait_for("typing waited for a previous display",
                             lambda: all(path.read_bytes() for _, _, path in tabs[:-1]), seconds=2)
            finally:
                gate.set()
            last = tabs[-2][1]
            frame = b""
            while b"ready>2" not in frame:
                msg = until(lambda m: m["type"] in ("replay", "output") and m["block_id"] == last)
                frame += b64decode(msg["data"])
            echo = round(1000 * (time.monotonic() - typed[-1]))
            if hold:
                send.finish(reply_id)
            for index, request in enumerate(requests):
                reply = send.finish(request)
                if index % 4 == 3:
                    assert reply["bytes_written"] == 1, reply
            wait_for("superseded display remained connected", lambda: len(meter.data()[0]) == 1)
            # The next control reply must not be confused with an abandoned ticket.
            send("saurus.state")
            times = []
            for i, (_, _, path) in enumerate(tabs[:-1]):
                received = check_log(path, str(i), (84+i, 30+i))[0]
                times.append(round(1000 * (received - typed[i])))
            assert not tabs[-1][-1].read_bytes()
            print(f"{Path(helper).name} rapid returns, held replies={hold}, shared={shared}, "
                  f"keys at PTYs {times} ms, final echo at helper {echo} ms", flush=True)


def shared_return(helper):
    """A peer can take the grid of a full-screen app while its data stream is parked."""
    with endpoint(REX) as lab, delayed(lab, .12) as address, ExitStack() as stack:
        tabs = [job(lab, name, screen="alternate") for name in ("Shared", "Other")]
        ids = [bid for _, bid, _ in tabs]
        send, until = stack.enter_context(bridge([helper, "-S", address, "--autostart=false"], lab.env))
        peer, _ = stack.enter_context(bridge([helper, "-S", lab.address, "--autostart=false"], lab.env, raw=True))
        send("saurus.subscribe")
        grid = dict(cols=87, rows=31, cell_width_px=9, cell_height_px=18)
        for i, (sid, bid, _) in enumerate(tabs):
            send("saurus.watch", blocks=ids[:i+1], visible_blocks=[bid],
                 prefetch_session_id=sid, interactive=bid, sizes={bid: grid})
            until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
        sid, bid, path = tabs[0]
        other = peer("session.attach", session_id=sid)["client_id"]

        def size():
            state = peer("block.method", session_id=sid, block_id=bid, method="size", args={})
            return state["owner"], state["columns"], state["rows"]

        owner, columns, rows = size()
        assert owner and owner != other and (columns, rows) == (87, 31)
        for key, width in zip("xy", (87, 126)):
            peer("block.method", method="resize", block_id=bid, session_id=sid,
                 args=dict(columns=width, rows=31, cell_width_px=9, cell_height_px=18))
            peer("session.own_block", session_id=sid, block_ids=[bid], mode="take")
            assert size() == (other, width, 31)
            watch = dict(blocks=ids, visible_blocks=[bid], prefetch_session_id=sid)
            opening = send.start("saurus.watch", **watch)
            focus = send.start("saurus.watch", **watch, interactive=bid)
            send.finish(opening)
            send.finish(focus)
            assert size() == (owner, 87, 31)
            send("block.method", method="write", block_id=bid, args={"data": key})
            until(lambda m: m["type"] == "output" and m["block_id"] == bid and key.encode() in b64decode(m["data"]))
            send("saurus.watch", blocks=ids, visible_blocks=[ids[1]], prefetch_session_id=tabs[1][0])
        check_log(path, "xy", (87, 31))
        assert not tabs[1][-1].read_bytes()
        print("Shared returns reclaimed unchanged and resized grids before typing.", flush=True)


def native(helper):
    with endpoint(REX) as lab, delayed(lab, .120) as address:
        tabs = [job(lab, name, screen="alternate") for name in ("First", "Second")]
        env = dict(lab.env, SAURUS_RESUME_INPUT=address, SAURUS_TEST_HELPER=str(Path(helper).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "remoteResumeTyping"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=45)
        assert proc.returncode == 0 and "remoteResumeTyping() passed" in proc.stdout, proc.stdout[-1800:]
        for (_, _, path), expected in zip(tabs, ("24ac", "35bd")):
            check_log(path, expected)
        for line in proc.stdout.splitlines():
            if line.startswith("Resumed terminal "):
                print(Path(helper).name, line, flush=True)


@contextmanager
def metered_app(reference, rtt, screen, count):
    """Route both apps' automation and terminal traffic through the same delayed primary."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = Meter()
        address = stack.enter_context(delayed(lab, rtt, meter=meter))
        local = metered_profile(stack, lab, primary=True, address=address)
        tabs = [job(lab, f"Tab{i}", screen=screen) for i in range(count)]
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))
        send, _ = stack.enter_context(bridge([SAURUS, "-S", lab.address, "--autostart=false"],
                                             local.env, raw=True))

        def action(name, **args):
            return send.start("client.perform", client_id=client, action=name, args=args)

        def measured(bid):
            size = json.loads(lab("block", "call", "size", "-b", bid))
            # A client can own the provisional 80x24 grid before AppKit
            # publishes a measurement for the window.
            if any(row["client_id"] == size.get("owner") for row in size.get("desired") or []):
                return size["columns"], size["rows"]

        yield lab, tabs, send, action, measured


def packaged_redraw(reference, rtt):
    """Type during the very first visit, then return to each redrawing program."""
    with metered_app(reference, rtt, "redraw", 5) as (lab, tabs, send, action, measured):
        initial = wait_for("first measured grid", lambda: next((t for t in tabs if measured(t[1])), None))
        tabs.remove(initial)
        time.sleep(.8)
        assert not any(measured(bid) for _, bid, _ in tabs)
        timings, provisional = [], []
        typed = {path: "" for _, _, path in tabs}
        for letter, (sid, bid, path) in zip("abcdefgh", tabs * 2, strict=True):
            start = time.monotonic()
            selection = action("session.select", session_id=sid)
            time.sleep(.020)
            key = action("pane.send_key", key=letter)
            send.finish(selection)
            send.finish(key)
            typed[path] += letter
            wait_for("key during redraw", lambda: path.read_bytes().count(b"\n") >= len(typed[path]))
            grid = wait_for("measured grid", lambda: measured(bid))
            times = check_log(path, typed[path])
            timings.append(round((times[-1] - start) * 1000, 1))
            # Rex can deliver a first key on the placeholder grid. Record
            # those separately and require the measured size for Saurus.
            actual = tuple(map(int, path.read_text().splitlines()[-1].split()[1:3]))
            if actual != grid:
                assert reference and actual == (80, 24) and len(typed[path]) == 1, (actual, grid)
                provisional.append(letter)
            # Allow the selected display to settle before the next switch.
            time.sleep(.35)
            lines = lab("capture", "-b", bid, "--trim").splitlines()
            assert lines[0] == "ready>" + typed[path] and lines[1].startswith("frame "), lines[:3]
        assert not initial[-1].read_bytes()
        for _, _, path in tabs:
            check_log(path, typed[path])
        print("Rex" if reference else "Saurus", round(rtt * 1000), "ms RTT, selection to PTY",
              "first", timings[:4], "return", timings[4:], "ms, provisional", provisional, flush=True)


def packaged_rapid(reference):
    with metered_app(reference, .120, "alternate", 4) as (_, tabs, send, action, measured):
        for sid, bid, _ in tabs:
            send.finish(action("session.select", session_id=sid))
            wait_for("measured grid", lambda: measured(bid))
            time.sleep(.5)
        grids = [measured(bid) for _, bid, _ in tabs]
        assert all(grids), grids

        requests, typed = [], []
        for key, (sid, _, _) in zip("abc", tabs[:-1]):
            requests.append(action("session.select", session_id=sid))
            time.sleep(.020)
            typed.append(time.monotonic())
            requests.append(action("pane.send_key", key=key))
            if key != "c":
                time.sleep(.040)
        for request in requests:
            send.finish(request)
        wait_for("missing scripted key", lambda: all(path.read_bytes() for _, _, path in tabs[:-1]))
        times = []
        for key, start, grid, (_, _, path) in zip("abc", typed, grids, tabs):
            received, = check_log(path, key, grid)
            times.append(round(1000 * (received - start)))
        assert not tabs[-1][-1].read_bytes()
        print("Rex" if reference else "Saurus", "rapid scripted keys at PTYs", times, "ms", flush=True)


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
        # Return to each session with an activation immediately followed by
        # an addressed input. The app must never type into the previous pane.
        returns = []
        for key, (sid, _, path) in zip("efgh", sessions):
            action("session.select", session_id=sid)
            returns.append(time.monotonic())
            action("pane.send_key", key=key)
            wait_for("key missing on return", lambda: path.read_bytes().count(b"\n") >= 2)
            time.sleep(.5)
        assert not initial[2].read_bytes()
        times = []
        for first, second, start, back, (_, bid, path) in zip("abcd", "efgh", starts, returns, sessions):
            final = size(bid)
            grid = None if reference else (final["columns"], final["rows"])
            a, b = check_log(path, first + second, grid)
            times.append((round(1000 * (a - start)), round(1000 * (b - back))))
        print("Rex received each key once." if reference else
              f"Saurus scripted key to PTY (first visit, return) ms {times}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="alternate timing runs with an older Saurus helper")
    parser.add_argument("--packaged", action="store_true", help="also run an isolated Saurus.app")
    parser.add_argument("--reference", action="store_true", help="also check delivery with an isolated Rex.app")
    parser.add_argument("--redraw", action="store_true", help="measure first keys during live full-screen redraws")
    parser.add_argument("--native", action="store_true", help="also read the rendered Ghostty view after swift test")
    args = parser.parse_args()
    if args.redraw:
        for rtt in (0, .120):
            packaged_redraw(False, rtt)
            if args.reference:
                packaged_redraw(True, rtt)
        sys.exit(0)
    for split in (False, True):
        trial(SAURUS, split=split, hold=True)
        if args.baseline:
            for _ in range(3):
                for helper in (args.baseline, SAURUS):
                    trial(helper, split=split, hold=False)
    resume(SAURUS, hold=True)
    rapid(SAURUS, hold=True)
    rapid(SAURUS, hold=True, shared=True)
    rapid(SAURUS, hold=False, interval=.170)
    shared_return(SAURUS)
    if args.baseline:
        for helper in (args.baseline, SAURUS):
            resume(helper, hold=False)
            rapid(helper, hold=False)
    if args.packaged:
        packaged(False)
        packaged_rapid(False)
    if args.reference:
        packaged(True)
        packaged_rapid(True)
    if args.native:
        if args.baseline:
            native(args.baseline)
        native(SAURUS)
