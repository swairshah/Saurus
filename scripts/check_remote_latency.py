"""Measure the desktop bridge against a private Rex server over a delayed socket."""

from base64 import b64decode, b64encode
from collections import deque
from contextlib import contextmanager, ExitStack
import json
from pathlib import Path
import select
import socket
from statistics import median
import subprocess
import sys
import threading
import time

from compare import ROOT, REX, SAURUS, endpoint
from reverse import bridge


@contextmanager
def delayed(lab, rtt, *, reply_gate=None, connections=None, meter=None, stranded=None):
    # Schedule bytes independently, so a burst pays one round trip rather
    # than an artificial sleep per packet. This covers both control and data.
    path = lab.home / "delayed.sock"
    stop = threading.Event()
    sockets = []

    def forward(src, dst, gate=None, downstream=False):
        queued = deque()
        probe = meter is not None and not downstream
        data_request = b"GET /api/data"
        prefix = b""
        try:
            while not stop.is_set():
                while queued and queued[0][0] <= time.monotonic():
                    while gate is not None and not gate.wait(.05):
                        if stop.is_set():
                            return
                    dst.sendall(queued.popleft()[1])
                wait = max(0, queued[0][0] - time.monotonic()) if queued else 0.05
                if select.select([src], [], [], wait)[0]:
                    data = src.recv(65536)
                    if not data:
                        # Simulate a lost link where the server still thinks
                        # the client is connected until a replacement arrives.
                        if stranded is not None:
                            if not downstream and src in stranded:
                                return
                            if downstream and dst in stranded:
                                stranded[dst].set()
                        # A graceful EOF follows the final frame. Preserve
                        # its delivery time unless the test cuts the link.
                        while queued:
                            due, chunk = queued.popleft()
                            if stop.wait(max(0, due - time.monotonic())):
                                return
                            dst.sendall(chunk)
                        break
                    if downstream and meter is not None:
                        meter.record(dst, len(data))
                    if probe and len(prefix) < len(data_request):
                        # Identify a terminal connection from the request path
                        # alone, even if the HTTP request arrives in pieces.
                        prefix += data[:len(data_request)-len(prefix)]
                        if prefix == data_request:
                            meter.open_data(src)
                    queued.append((time.monotonic() + rtt / 2, data))
            dst.shutdown(socket.SHUT_WR)
        except (OSError, ValueError):
            pass
        finally:
            if probe:
                meter.close_data(src)

    def accept():
        while not stop.is_set():
            try:
                client, _ = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            remote = socket.socket(socket.AF_UNIX)
            remote.connect(str(lab.home / "server.sock"))
            if connections is not None:
                connections.append(time.monotonic())
            if meter is not None:
                meter.accept(client)
            sockets.extend([client, remote])
            # Some tests delay only sockets accepted after the initial mount.
            gate = reply_gate() if callable(reply_gate) else reply_gate
            for pair in [(client, remote), (remote, client, gate, True)]:
                threading.Thread(target=forward, args=pair, daemon=True).start()

    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        listener.listen()
        listener.settimeout(.1)
        worker = threading.Thread(target=accept, daemon=True)
        worker.start()
        try:
            yield "unix://" + str(path)
        finally:
            stop.set()
            worker.join(timeout=1)
            for s in sockets:
                s.close()


def check():
    rtt = 0.04
    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        # A freshly signed executable may incur one-time macOS launch checks.
        subprocess.run([SAURUS, "--version"], env=lab.env, check=True, capture_output=True, timeout=10)
        for i in range(3):
            name = "lab" + str(i)
            lab("new", name, "--shell=none", "--", "/bin/sh", "-c",
                "stty -echo -icanon; printf ready; exec /bin/cat")
            lab("window", "new", "other", "-s", name, "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        first = json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]
        bid = first["focused_block_id"]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            start = time.monotonic()
            send("saurus.subscribe", label="Delay lab")
            state = until(lambda m: m["type"] == "state")
            assert len(state["state"]["sessions"]) == 3
            connect = time.monotonic() - start
            start = time.monotonic()
            send("saurus.watch", blocks=[bid])
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            assert b"ready" in b64decode(replay["data"])
            attach = time.monotonic() - start

            def burst(repetitions=1):
                text = b"abcdefghijklmnopqrstuvwxyz" * repetitions
                start = time.monotonic()
                ids = [send.start("block.method", block_id=bid, method="write",
                                  args={"base64": b64encode(bytes([b])).decode()}) for b in text]
                echo = b""
                while len(echo) < len(text):
                    chunk = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
                    echo += b64decode(chunk["data"])
                elapsed = time.monotonic() - start
                assert echo == text, echo
                for key in ids:
                    assert send.finish(key)["bytes_written"] == 1
                return elapsed

            typing = burst()
            lab("session", "rename", "lab0", "changed")
            time.sleep(.05)
            busy = burst()
            print(f"{Path(SAURUS).name} at {rtt*1000:.0f} ms RTT, 3 sessions / 6 panes"
                  f" | connect {connect:.3f}s | watch {attach:.3f}s"
                  f" | 26 keys {typing:.3f}s | during refresh {busy:.3f}s", flush=True)
            assert connect < rtt * 20 and typing < rtt * 9 and busy < rtt * 12
            # More than one input queue, including every original receipt.
            burst(12)

            # A background build may update its title more often than a
            # metadata round trip. No echo should have to wait for that loop.
            lab("window", "new", "build", "-s", "changed", "--shell=none", "--", "/bin/sh", "-c",
                r"""i=0; while [ "$i" -lt 100 ]; do i=$((i+1)); printf '\033]2;Build-%d\007' "$i"; sleep .04; done; exec /bin/cat""")
            until(lambda m: m["type"] == "state" and "Build-" in json.dumps(m["state"]))
            samples = []
            for key in "live-key-echo":
                start = time.monotonic()
                token = send.start("block.method", block_id=bid, method="write", args={"data": key})
                echoed = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
                samples.append(time.monotonic() - start)
                assert b64decode(echoed["data"]) == key.encode()
                assert send.finish(token)["bytes_written"] == 1
                time.sleep(.025)
            print(f"Median echo during continuous title changes {median(samples)*1000:.0f} ms", flush=True)
            assert median(samples) < rtt * 3, samples


def input_during_path_lookup():
    # Quick Look can request up to 24 folders from the same viewport. Typing
    # must not wait for a round trip per folder, even when one is missing.
    rtt = .12
    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        folders = [f"folder-{i}" for i in range(12)]
        for name in folders[1:]:
            (lab.home / name).mkdir()
            (lab.home / name / (name + ".txt")).touch()
        session = json.loads(lab("new", "Lookup", "--json", "--cwd", str(lab.home),
                                 "--shell=none", "--", "/bin/sh", "-c",
                                 "stty raw -echo; printf ready; exec /bin/cat"))
        bid = session["initial_windows"][0]["block_ids"][0]
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe", label="Path lab")
            until(lambda m: m["type"] == "state")
            send("saurus.watch", blocks=[bid])
            until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            start = time.monotonic()
            reads = [send.start("block.method", block_id=bid, method="list_dir",
                                args=dict(path=name, files=True, limit=2000)) for name in folders]
            key = send.start("block.method", block_id=bid, method="write", args={"data": "k"})
            echoed = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
            elapsed = time.monotonic() - start
            assert b64decode(echoed["data"]) == b"k" and send.finish(key)["bytes_written"] == 1
            assert send.finish(reads[0])["status"] == "missing"
            for name, token in zip(folders[1:], reads[1:]):
                result = send.finish(token)
                assert result["status"] == "ok" and result["entries"] == [
                    dict(name=name + ".txt", file=True)], result
            print(f"Key echo behind {len(reads)} directory reads at 120 ms RTT: {elapsed:.3f}s", flush=True)
            assert elapsed < 4 * rtt


def many_sessions(helpers=(SAURUS,), *, count=24, restore=False):
    # One server and the same terminal state for each helper. Preflight
    # each executable so first-run macOS checks don't count as network time.
    connections = []
    with endpoint(REX) as lab, delayed(lab, .12, connections=connections) as address, ExitStack() as stack:
        for helper in set(helpers):
            subprocess.run([helper, "--version"], env=lab.env, check=True, capture_output=True, timeout=10)
        ids = []
        for i in range(count):
            name = f"project-{i:02}"
            (lab.home / name).mkdir()
            created = json.loads(lab(
                "new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                r'''cd "$1" && stty raw -echo && printf '\033]2;%s\007ready' "$2"; exec /bin/cat''',
                "pane", str(lab.home / name), name))
            ids.append(created["session_id"])
        startup = {}
        if restore:
            # The saved window is in the last session. A different viewer
            # has since opened another tab there and owns its grid.
            saved = created["initial_windows"][0]
            sid = ids[-1]
            startup = dict(preferred_session_id=sid, attach_session_ids=ids, startup_window_id=saved["window_id"])
            observer, _ = stack.enter_context(bridge(
                [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True))
            owner = observer("session.attach", session_id=sid)["client_id"]
            opts = dict(shell="none", command=["/bin/cat"])
            layout = dict(block=dict(flavor="com.superlogical.terminal.shell", options=opts))
            other, = observer("session.new_window", session_id=sid, focus=True, layout=layout)["block_ids"]
            observer("session.own_block", session_id=sid, block_ids=[other], mode="take")
            observer("block.method", session_id=sid, block_id=other, method="resize",
                     args=dict(columns=137, rows=36, cell_width_px=10, cell_height_px=20))
        for i, helper in enumerate(helpers):
            connections.clear()
            with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
                start = time.monotonic()
                send("saurus.subscribe", label="Desktop", prepare_selected=True, layout_first=True, **startup)
                state = until(lambda m: m["type"] == "state")["state"]
                sessions = state["sessions"]
                connected = time.monotonic() - start
                assert [s["session_id"] for s in sessions] == ids
                early = sessions[0]["windows"][0]["layers"][0]["blocks"][0].get("metadata_pending")
                if helper == SAURUS:
                    assert early, "selected terminal waited for sidebar metadata"
                if restore:
                    assert state["active_session_id"] == sid
                    bid, = saved["block_ids"]
                    if helper == SAURUS:
                        assert len(connections) == 2, "expected only control and saved tab before layout"
                else:
                    bid = sessions[0]["windows"][0]["focused_block_id"]
                send.start("saurus.prepare_tab", block_id=bid)
                grid = {"cols": 91, "rows": 31, "cell_width_px": 9, "cell_height_px": 17}
                # A measured preview may reach Ghostty before the server
                # acknowledges ownership. Time the actual frame and echo.
                watch = send.start("saurus.watch", blocks=[bid], interactive=bid, sizes={bid: grid})
                replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
                assert b"ready" in b64decode(replay["data"])
                screen = time.monotonic() - start
                key = str(i % 10)
                typed = send.start("block.method", block_id=bid, method="write", args={"data": key})
                result = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
                assert b64decode(result["data"]) == key.encode()
                echo = time.monotonic() - start
                send.finish(watch)
                assert send.finish(typed)["bytes_written"] == 1
                if restore:
                    current = observer("block.method", session_id=sid, block_id=other, method="size", args={})
                    assert current["owner"] == owner and current["columns"] == 137, current
                    assert len(connections) == 2, "unexpected display opened on reconnect"
                if early:
                    sessions = until(lambda m: m["type"] == "state")["state"]["sessions"]
                    assert [s["session_id"] for s in sessions] == ids
                for s in sessions:
                    pane = s["windows"][0]["layers"][0]["blocks"][0]
                    assert pane["title"] == s["label"] == Path(pane["cwd"]).name, pane
                    assert pane["program"] == "cat", pane
                    assert "metadata_pending" not in pane
                label = "session" if count == 1 else "sessions"
                if restore:
                    label += " restoring inactive tab"
                print(f"{Path(helper).name} at 120 ms RTT, {count} {label} | list {connected:.3f}s"
                      f" | replay {screen:.3f}s | echo {echo:.3f}s", flush=True)


def startup_split(server, *, early=False):
    """Only the selected window may read ahead. Layout must precede output."""
    gate = threading.Event()
    gate.set()
    connections = []
    with endpoint(server) as lab, delayed(lab, .120 if early else .04, reply_gate=gate,
                                          connections=connections) as address:
        def session(name):
            row = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                 f"stty raw -echo; printf '{name}>'; exec /bin/cat"))
            return row["session_id"], row["initial_windows"][0]["block_ids"][0]

        other, hidden = session("background")
        sid, left = session("selected")
        lab("split", "-b", left, "--shell=none", "--", "/bin/sh", "-c",
            "stty raw -echo; printf 'split>'; exec /bin/cat")
        view = json.loads(lab("session", "inspect", sid, "--json"))
        right, = [b["block_id"] for b in view["windows"][0]["layers"][0]["blocks"] if b["block_id"] != left]
        command = [SAURUS, "-S", address, "--autostart=false"]
        ids = [other, sid]

        def size(bid):
            return json.loads(lab("block", "call", "size", "-b", bid))

        with bridge(command, lab.env) as (send, until):
            send("saurus.subscribe", preferred_session_id=sid, attach_session_ids=ids)
            until(lambda m: m["type"] == "state")
            time.sleep(.12)
            assert len(connections) == 1, "inactive host opened display connections"
        connections.clear()
        with bridge(command, lab.env) as (send, until):
            send("saurus.subscribe", prepare_selected=True, preferred_session_id=sid, attach_session_ids=ids,
                 layout_first=early)
            state = until(lambda m: m["type"] == "state")
            public = bool(state.get("public_bridge"))
            assert public == (server == REX)
            if not early:
                time.sleep(.16)
            # Saurus Server multiplexes display and control on one socket.
            expected = 3 if public else 1
            if not early:
                assert len(connections) == expected, (connections, expected)
            for bid in [left, right, hidden]:
                assert not size(bid).get("owner"), "claimed a pane before layout"
            sizes = {b: dict(cols=65+i, rows=27, cell_width_px=9, cell_height_px=18)
                     for i, b in enumerate([left, right])}
            if public and not early:
                gate.clear()
            try:
                watch = send.start("saurus.watch", blocks=[left, right], visible_blocks=[left, right],
                                   interactive=left, prefetch_session_id=sid, sizes=sizes)
                pending = {left: b"selected>", right: b"split>"}
                while pending:
                    msg = until(lambda m: m["type"] in ("replay", "output"))
                    assert msg["type"] == "replay"
                    assert pending.pop(msg["block_id"]) in b64decode(msg["data"])
            finally:
                gate.set()
            send.finish(watch)
            assert not size(hidden).get("owner")
            for bid, grid in sizes.items():
                current = size(bid)
                assert current["owner"] and current["columns"] == grid["cols"], current
                send("block.method", block_id=bid, method="write", args={"data": "ok"})
                echo = b""
                while len(echo) < 2:
                    msg = until(lambda m: m["type"] in ("replay", "output") and m["block_id"] == bid)
                    assert msg["type"] == "output"
                    echo += b64decode(msg["data"])
                assert echo == b"ok"
            assert len(connections) == expected, "opened duplicate terminal streams"
            mode = "during startup" if early else "before resize replies" if public else "on the control connection"
            print(f"{Path(server).name} restored the selected split {mode} and left the other session idle.")


def ordered_input():
    # Pace mouse motion, scrolling and typing as separate events, so the
    # result measures time in the bridge's input queue as well as wire RTT.
    rtt = .17
    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        lab("new", "events", "--shell=none", "--", "/bin/sh", "-c",
            "stty raw -echo; printf ready; exec /bin/cat")
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Ordered input")
            send("saurus.watch", blocks=[bid])
            assert b"ready" in b64decode(until(lambda m: m["type"] == "replay")["data"])
            events = [f"\033[<35;1;{i}M" for i in range(1, 10)]
            events += ["\033[<64;1;9M", "\033[<65;1;9M", "π", "a", "界", "b", "\r"]
            requests = []
            for v in events:
                time.sleep(.016)
                last = time.monotonic()
                requests.append(send.start("block.method", block_id=bid, method="write",
                                           args={"base64": b64encode(v.encode()).decode()}))
            status = send.start("block.method", block_id=bid, method="size", args={})
            expected, echo = "".join(events).encode(), b""
            while len(echo) < len(expected):
                echo += b64decode(until(lambda m: m["type"] == "output")["data"])
            latency = time.monotonic() - last
            assert echo == expected, echo
            for token, v in zip(requests, events):
                assert send.finish(token)["bytes_written"] == len(v.encode())
            assert send.finish(status)["columns"] > 0
            print(f"170 ms RTT, mixed mouse, wheel and UTF-8 input in order, last echo {latency*1000:.0f} ms")
            assert latency < 1.5 * rtt, latency


def ordered_resizes():
    # A split drag changes two Ghostty grids on every tick. The final
    # character must see the last size, even if no reply has arrived yet.
    rtt = .120
    command = ("import os, tty; tty.setraw(0); os.write(1, b'ready>'); "
               "key = os.read(0, 1); os.write(1, key + str(os.get_terminal_size().columns).encode()); "
               "os.read(0, 1)")
    shell = ["--json", "--shell=none", "--", sys.executable, "-c", command]

    def grid(width):
        return dict(cols=width, rows=25, cell_width_px=9, cell_height_px=18)

    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        first = json.loads(lab("new", "drag", *shell))["initial_windows"][0]["block_ids"][0]
        second = json.loads(lab("split", "--split", "right", "-b", first, *shell))["block_ids"][0]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            send("saurus.watch", blocks=[first, second], sizes={first: grid(55), second: grid(55)})
            for bid in (first, second):
                replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
                assert b"ready>" in b64decode(replay["data"])
            requests = []
            for i in range(1, 19):
                time.sleep(.016)
                for bid, width in ((first, 55 + i), (second, 55 - i)):
                    requests.append(send.start("block.method", block_id=bid, method="resize", args=grid(width)))
            start = time.monotonic()
            keys = [send.start("block.method", block_id=bid, method="write", args={"data": key})
                    for bid, key in ((first, "a"), (second, "b"))]
            for bid, expected in ((first, b"a73"), (second, b"b37")):
                result = b""
                while len(result) < len(expected):
                    result += b64decode(until(lambda m: m["type"] == "output" and m["block_id"] == bid)["data"])
                assert result == expected, result
            elapsed = time.monotonic() - start
            for token in requests:
                assert send.finish(token) == {}
            for token in keys:
                assert send.finish(token)["bytes_written"] == 1
            for bid, expected in ((first, 73), (second, 37)):
                size = send("block.method", block_id=bid, method="size", args={})
                assert (size["columns"], size["rows"], size["cell_width_px"], size["cell_height_px"]) == (
                    expected, 25, 9, 18), size
            print(f"120 ms RTT, both terminals echoed on their final grids in {1000 * elapsed:.0f} ms")
            assert elapsed < 3 * rtt, elapsed


def input_during_divider_move():
    # Hold all replies, including the first layout revision. The independent
    # CLI must see the divider, both grid sizes and the input before release.
    gate = threading.Event()
    gate.set()
    with endpoint(REX) as lab, delayed(lab, .04, reply_gate=gate) as address:
        shell = ["--json", "--shell=none", "--", "/bin/sh", "-c",
                 "stty raw -echo; printf 'ready>'; exec /bin/cat"]
        first = json.loads(lab("new", "split", *shell))["initial_windows"][0]["block_ids"][0]
        second = json.loads(lab("split", "--split", "right", "-b", first, *shell))["block_ids"][0]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            state = until(lambda m: m["type"] == "state")["state"]
            layer = state["sessions"][0]["windows"][0]["layers"][0]
            split = layer["layout"]["split_id"]
            send("saurus.watch", blocks=[first, second])
            for bid in (first, second):
                until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            gate.clear()
            try:
                drag = send.start("session.resize_pane", block_id=first, split_id=split, ratio=.625)
                requests = [send.start("block.method", block_id=bid, method="resize",
                                       args=dict(cols=cols, rows=24, cell_width_px=9, cell_height_px=18))
                            for bid, cols in ((first, 75), (second, 45))]
                key = send.start("block.method", block_id=first, method="write", args={"data": "free"})
                deadline = time.monotonic() + 2
                while "ready>free" not in lab("capture", "-b", first, "--trim"):
                    if time.monotonic() > deadline:
                        raise TimeoutError("typing waited for a layout reply")
                    time.sleep(.02)
                for bid, cols in ((first, 75), (second, 45)):
                    assert json.loads(lab("block", "call", "size", "-b", bid))["columns"] == cols
                result = json.loads(lab("session", "inspect", "split", "--json"))
                assert result["windows"][0]["layers"][0]["layout"]["split"]["ratio"] == .625
            finally:
                gate.set()
            assert send.finish(drag)["revision"] > 0
            for token in requests:
                assert send.finish(token) == {}
            assert send.finish(key)["bytes_written"] == 4
            assert lab("capture", "-b", second, "--trim").strip() == "ready>"
            print("Both grids and the key reached Rex before any divider reply was released.")


def input_during_focus(*, fullscreen=False):
    # Focus and an optional activation arrive just before the first key.
    # Hold all replies to prove rapid switches cannot redirect or stall it.
    gate = threading.Event()
    gate.set()
    with endpoint(REX) as lab, delayed(lab, .12, reply_gate=gate) as address:
        screen = r"\033[?1049h\033[H" if fullscreen else ""
        shell = ["--json", "--shell=none", "--", "/bin/sh", "-c",
                 f"stty raw -echo; printf '{screen}ready>'; exec /bin/cat"]
        info = json.loads(lab("new", "focus", *shell))
        first = info["initial_windows"][0]["block_ids"][0]
        second = json.loads(lab("split", "--split", "right", "-b", first, *shell))["block_ids"][0]
        panes = [first, second]
        watch = dict(blocks=panes, visible_blocks=panes, notify_paused=True, prefetch_session_id=info["session_id"])
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            until(lambda m: m["type"] == "state")
            grid = dict(cols=60, rows=24, cell_width_px=9, cell_height_px=18)
            send("saurus.watch", **watch, interactive=second, sizes={bid: grid for bid in panes})
            for bid in panes:
                replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
                assert b"ready>" in b64decode(replay["data"])
            send("saurus.state")
            pending = []

            def focus_and_type(bid, char):
                pending.append(send.start("session.focus_block", block_id=bid))
                if fullscreen:
                    pending.append(send.start("saurus.watch", **watch, interactive=bid))
                return send.start("block.method", block_id=bid, method="write", args={"data": char})

            elapsed = []
            for i, bid in enumerate(panes * 3):
                time.sleep(.28)
                start = time.monotonic()
                key = focus_and_type(bid, str(i))
                until(lambda m: m["type"] == "output" and m["block_id"] == bid and
                      str(i).encode() in b64decode(m["data"]))
                elapsed.append(round(1000 * (time.monotonic() - start)))
                assert send.finish(key)["bytes_written"] == 1
            for token in pending:
                send.finish(token)
            pending.clear()
            gate.clear()
            try:
                keys = [focus_and_type(bid, char) for bid, char in zip(panes * 3, "abcde")]
                # A subsequent layout read must wait for the entire focus queue.
                read = send.start("saurus.state")
                for bid, expected in [(first, "ready>024ace"), (second, "ready>135bd")]:
                    deadline = time.monotonic() + 2
                    while lab("capture", "-b", bid, "--trim").strip() != expected:
                        if time.monotonic() > deadline:
                            raise TimeoutError("focus or grid checks stalled or misdirected typing")
                        time.sleep(.02)
            finally:
                gate.set()
            for token in pending:
                send.finish(token)
            for token in keys:
                assert send.finish(token)["bytes_written"] == 1
            window = send.finish(read)["state"]["sessions"][0]["windows"][0]
            assert window["focused_block_id"] == first
            assert json.loads(lab("session", "inspect", "focus", "--json"))["windows"][0]["focused_block_id"] == first
            print(f"Rex Server, {'full screen' if fullscreen else 'shell'} split at 120 ms RTT, "
                  f"focus to echo {elapsed} ms, median {median(elapsed)} ms. Five keys arrived before replies.")
            assert median(elapsed) < 240, elapsed


def forwarded_input(server):
    # Interleave a direct write, a forwarded shortcut and a local Lua
    # fallback. A release must never pass its press or run a second callback.
    rtt = .17
    with endpoint(server) as lab, delayed(lab, rtt) as address:
        lab("new", "keys", "--shell=none", "--", "/bin/sh", "-c",
            "stty raw -echo; printf '\\033[>31uready'; exec /bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        pane = dict(block_id=bid, session_id=sid)
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Forwarded keys")
            send("saurus.watch", blocks=[bid])
            assert b"ready" in b64decode(until(lambda m: m["type"] == "replay")["data"])
            messages = []
            def write(value):
                messages.append(("block.method", dict(block_id=bid, method="write",
                                                    args={"data": value}), {"bytes_written": len(value)}))
            write("start")
            for action, x in (("press", 0), ("release", 3)):
                mouse = dict(action=action, button="left", x=x, y=0, mods="shift")
                messages.append(("block.event", dict(**pane, event=dict(type="mouse", payload=mouse)), {}))
            wheel = dict(type="wheel", payload=dict(x=1, y=0, delta_y=-8))
            messages.append(("block.event", dict(**pane, event=wheel), {}))
            for k in "abcd":
                for action in ("press", "repeat", "release"):
                    key = dict(key="key_" + k, text=k, action=action, unshifted_codepoint=ord(k))
                    if k in "ac":
                        messages.append(("client.key", dict(**pane, key=key), {"handled": False}))
                    else:
                        messages.append(("block.event", dict(**pane, event=dict(type="key", payload=key)), {}))
                write("-")
            write("end")
            frame = "\x1b[{0};;{0}u\x1b[{0};1:2;{0}u\x1b[{0};1:3u-"
            expected = ("start" + "".join(frame.format(ord(k)) for k in "abcd") + "end").encode()

            def run(inputs, wanted, delay):
                tokens = []
                for method, payload, result in inputs:
                    if delay:
                        time.sleep(delay)
                    last = time.monotonic()
                    tokens.append((send.start(method, **payload), result))
                echo = b""
                while len(echo) < len(wanted):
                    echo += b64decode(until(lambda m: m["type"] == "output")["data"])
                latency = time.monotonic() - last
                assert echo == wanted, echo[:256]
                for token, result in tokens:
                    assert send.finish(token) == result
                return latency

            latency = run(messages, expected, .009)
            print(f"{Path(server).name} 170 ms RTT, interleaved key, block event and write, last echo {latency*1000:.0f} ms", flush=True)
            assert latency < 2 * rtt, latency
            # Fill the ordered queue without pauses. A write handled directly
            # on the socket would overtake the preceding key or key-up.
            copies = 18
            run(messages * copies, expected * copies, 0)
            print(f"{Path(server).name} {len(messages)*copies} consecutive input requests arrived in order.", flush=True)


def desktop(server, rtt=.04, *, bash=None, redraw=False, take=False):
    with endpoint(server) as lab, delayed(lab, rtt) as address:
        measured = lab.home / "typing-grid"
        if bash:
            bash.start(lab)
        else:
            # The redraw fixture expects a viewer-local font change. It
            # advertises redraw but has no shell to handle a real SIGWINCH.
            assert not (take and redraw)
            prompt = r"\033]133;A;redraw=1\007user@server:~/play$ \033]133;B\007" if redraw else "user@server:~/play$ "
            after = r"\033]133;C\007\r\nnext$ " if redraw else r"\nnext$ "
            lab("new", "reflow", "--shell=none", "--", "/bin/sh", "-c",
                r"""read -r line; stty raw -echo; printf '\033c'
                for i in 1 2 3 4 5 6 7; do printf '%100s\r\n' x; done
                printf "$1"; dd bs=1 count=1 2>/dev/null; stty size > "$3"
                dd bs=1 count=2 2>/dev/null; printf "$2"; exec /bin/cat""",
                "reflow", prompt, after, str(measured))
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env) as (send, until):
            send("saurus.subscribe", label="Owner")
            send("block.method", block_id=bid, method="resize", args={"cols": 80, "rows": 24})
            send("saurus.watch", blocks=[bid])
            until(lambda m: m["type"] == "replay")
            send("block.method", block_id=bid, method="write", args={"data": "go\r"})
            output = b""
            while b"play$ " not in output:
                output += b64decode(until(lambda m: m["type"] == "output")["data"])
            env = dict(lab.env, SAURUS_REFLOW_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
            if bash:
                env["SAURUS_BASH_REFLOW"] = "1"
            if take:
                env["SAURUS_TAKE_SHELL"] = "1"
            proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "remotePromptAfterReflow"],
                                  cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=45)
            assert proc.returncode == 0 and "remotePromptAfterReflow() passed" in proc.stdout, proc.stdout[-1500:]
            if bash:
                bash.check(lab, until, proc.stdout)
            else:
                rows, cols = map(int, measured.read_text().split())
                if take:
                    assert cols > 100 and rows > 15, (cols, rows)
                else:
                    assert (cols, rows) == (80, 24)
            if not take:
                assert send("block.method", block_id=bid, method="size", args={})["columns"] == 80
            kind = "redraw-enabled" if redraw else "plain"
            visit = "selection" if take else "restore"
            print(f"Native Mac Ghostty displayed consecutive commands and {kind} prompts across a resize on {Path(server).name} ({visit}).")


def first_wheel(server):
    # Neither a click nor a mouse-moved event precedes the first scroll.
    with endpoint(server) as lab, delayed(lab, .160) as address:
        app = lab.home / "wheel.py"
        app.write_text(r"""
import os, re, tty
tty.setraw(0)
os.write(1, b"\033[?1049h\033[?1003h\033[?1006h\033[HREADY")
data = b""
while True:
    data += os.read(0, 1)
    match = re.search(rb"\033\[<(6[45]);(\d+);(\d+)M", data)
    if match:
        os.write(1, b"\033[2;1HWHEEL " + b" ".join(match.groups()))
        data = b""
""")
        for name in ("first", "abandoned", "history", "second"):
            if name == "history":
                lab("new", name, "--shell=none", "--", "/bin/sh", "-c",
                    "i=0; while [ $i -lt 200 ]; do echo row $i; i=$((i+1)); done; exec /bin/cat")
            else:
                lab("new", name, "--shell=none", "--", sys.executable, str(app))
        env = dict(lab.env, SAURUS_WHEEL_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "scrollImmediatelyAfterTabSwitch"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=45)
        assert proc.returncode == 0 and "scrollImmediatelyAfterTabSwitch() passed" in proc.stdout, proc.stdout[-1900:]
        print(f"{Path(server).name} passed early scroll, mouse coordinates, parked pane cancellation and history.")


def replay_boundaries(server):
    # The first viewer provides an exact byte fence. No sleeps or estimates
    # of how much data the server has received before the second attaches.
    with endpoint(server) as lab:
        cases = ((b"\x1b[48;2;22", b";43;33mhi"), (b"\x1b[2;", b"4Hhi"),
                 (b"\xe7\x95", b"\x8chi"), (b"\x1b]2;new", b" title\x07hi"),
                 (b"\x1b[?10", b"49h\x1b[Hhi"))
        prompt = b"\x1bc\x1b]133;A;redraw=1\x07shell> \x1b]133;B\x07" + b"1234567890" * 6
        trials = [(cols, head + start, start, tail)
                  for cols, head in [(80, b"\x1bcshell>"), (46, prompt)] for start, tail in cases]
        program = f"""
import os, tty
tty.setraw(0)
os.write(1, b"ready")
for _, beginning, _, tail in {trials!r}:
    for part in (beginning, tail):
        while os.read(0, 1) != b"g":
            pass
        os.write(1, part)
os.read(0, 1)
"""
        lab("new", "join", "--shell=none", "--", sys.executable, "-c", program)
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env) as (a, read_a), bridge(cli, lab.env) as (b, read_b):
            for send in (a, b):
                send("saurus.subscribe", label="join")
                send("block.method", block_id=bid, method="resize", args={"cols": 80, "rows": 24})
            a("saurus.watch", blocks=[bid])
            ready = b""
            while b"ready" not in ready:
                ready += b64decode(read_a(lambda m: m["type"] in ("replay", "output"))["data"])

            def send_bytes(data):
                a("block.method", block_id=bid, method="write", args={"data": "g"})
                seen = b""
                while len(seen) < len(data):
                    seen += b64decode(read_a(lambda m: m["type"] == "output")["data"])
                assert seen == data

            for cols, beginning, start, tail in trials:
                send_bytes(beginning)
                grid = dict(cols=cols, rows=24, cell_width_px=8, cell_height_px=16)
                b("saurus.watch", blocks=[bid], sizes={bid: grid})
                snapshot = b64decode(read_b(lambda m: m["type"] == "replay")["data"])
                assert snapshot.endswith(start), (start, snapshot[-60:])
                assert b"shell>" in snapshot
                if cols != 80:
                    assert b"1234567890" * 6 in snapshot, snapshot[-240:]
                    assert a("block.method", block_id=bid, method="size", args={})["columns"] == 80
                send_bytes(tail)
                seen = b""
                while len(seen) < len(tail):
                    seen += b64decode(read_b(lambda m: m["type"] == "output")["data"])
                assert seen == tail
                b("saurus.watch", blocks=[])
            print(f"{Path(server).name} preserved five partial sequences on both equal and narrower viewing grids.")


def input_during_handoff():
    # Hold every response to the foreground client. A second connection must
    # see input reach the PTY *before* the bridge knows who owns the grid.
    gate = threading.Event()
    gate.set()
    connections = []
    with endpoint(REX) as lab, delayed(lab, .04, reply_gate=gate, connections=connections) as address:
        lab("new", "handoff", "--shell=none", "--", "/bin/sh", "-c",
            r"""stty raw -echo; printf '\033[?1049h\033[Hready'; exec /bin/cat""")
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (a, read_a), \
             bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (b, read_b):
            for send, read, width in ((a, read_a, 143), (b, read_b, 127)):
                send("saurus.subscribe", label=f"viewer {width}")
                send("block.method", block_id=bid, method="resize", args={"cols": width, "rows": 32})
                send("saurus.watch", blocks=[bid])
                assert b"ready" in b64decode(read(lambda m: m["type"] == "replay")["data"])
            assert a("block.method", block_id=bid, method="size", args={})["columns"] == 143
            # Drain any subscription state changes before freezing the link.
            b("saurus.state")
            opened = len(connections)
            gate.clear()
            try:
                prep = b.start("saurus.prepare_tab", block_id=bid)
                take = b.start("saurus.watch", blocks=[bid], interactive=bid)
                key = b.start("block.method", block_id=bid, method="write", args={"data": "X"})
                data = b""
                while b"X" not in data:
                    data += b64decode(read_a(lambda m: m["type"] == "output")["data"])
                assert a("block.method", block_id=bid, method="size", args={})["columns"] == 143
            finally:
                gate.set()
            assert b.finish(key)["bytes_written"] == 1
            b.finish(prep)
            b.finish(take)
            snapshot = b64decode(read_b(lambda m: m["type"] == "replay")["data"])
            assert snapshot.count(b"readyX") == 1
            assert a("block.method", block_id=bid, method="size", args={})["columns"] == 127
            assert len(connections) == opened, "handoff opened another connection"
            print("Rex received input with grid replies held. The replacement screen contained the key. Reused the original connection.")


def recover_stream():
    # An unfinished color command prevents a resize marker from reaching
    # ground. Rex requests a new data connection while control stays valid.
    connections = []
    with endpoint(REX) as lab, delayed(lab, .04, connections=connections) as address:
        for name in ("stalled", "live"):
            lab("new", name, "--shell=none", "--", "/bin/sh", "-c",
                "stty raw -echo; printf ready; exec /bin/cat")
        panes = [json.loads(lab("block", "ls", "-s", name, "--json"))["blocks"][0]["block_id"]
                 for name in ("stalled", "live")]
        stalled, live = panes
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Reconnect one pane")

            def terminal(bid, method, **args):
                return send("block.method", block_id=bid, method=method, args=args)

            def read(bid, kind):
                return b64decode(until(lambda m: m["type"] == kind and m["block_id"] == bid)["data"])

            def echo(bid, data):
                terminal(bid, "write", data=data)
                received = b""
                while len(received) < len(data):
                    received += read(bid, "output")
                assert received == data.encode()

            for bid in panes:
                terminal(bid, "resize", cols=80, rows=24)
            send("saurus.watch", blocks=panes)
            for bid in panes:
                assert b"ready" in read(bid, "replay")
            owner = terminal(stalled, "size")["owner"]
            assert owner and terminal(live, "size")["owner"] == owner
            opened = len(connections)
            echo(stalled, "\033[48;2;23;")
            terminal(stalled, "resize", cols=101, rows=32)
            echo(live, "before")
            replacement = read(stalled, "replay")
            assert b"ready" in replacement and replacement.endswith(b"\033[48;2;23;")
            echo(stalled, "33;43mrestored\033[0m")
            echo(live, "after")
            assert terminal(stalled, "size")["columns"] == 101
            assert terminal(live, "size")["columns"] == 80
            assert all(terminal(bid, "size")["owner"] == owner for bid in panes)
            assert len(connections) == opened + 1
            print("Reconnected only the stalled Rex pane and kept both owners, input and color state.")


def handoff(server):
    with endpoint(server) as lab:
        lab("new", "active", "--shell=none", "--", "/bin/sh", "-c",
            r"""stty raw -echo; printf '\033cprimary>\033[?1049h\033[?1003h\033[?1006h\033[Hstate-A'; exec /bin/cat""")
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env) as (a, read_a), bridge(cli, lab.env) as (b, read_b):
            def size():
                return a("block.method", block_id=bid, method="size", args={})

            for send, read, width, height in ((a, read_a, 143, 36), (b, read_b, 127, 32)):
                send("saurus.subscribe", label=f"viewer {width}")
                send("block.method", block_id=bid, method="resize", args={"cols": width, "rows": height})
                send("saurus.watch", blocks=[bid])
                read(lambda m: m["type"] == "replay")
            assert size()["columns"] == 143
            for _ in range(4):
                for send, read, width in ((b, read_b, 127), (a, read_a, 143)):
                    send("saurus.watch", blocks=[bid], interactive=bid)
                    data = b64decode(read(lambda m: m["type"] == "replay")["data"])
                    assert b"state-A" in data and b"primary>" in data
                    assert size()["columns"] == width
                    send("saurus.watch", blocks=[bid], interactive=bid)
                    assert size()["columns"] == width
            print(f"{Path(server).name} preserved both screens through eight foreground handoffs.")


def prefetch_input(*, startup=False, hold_opening=False):
    gate = threading.Event()
    gate.set()
    opening = threading.Event()
    connections = []

    def replies():
        return opening if hold_opening and len(connections) == 2 else gate

    with endpoint(REX) as lab, delayed(lab, .04, reply_gate=replies, connections=connections) as address:
        for n in range(3):
            args = ("new", "tabs") if not n else ("window", "new", f"tab{n}", "-s", "tabs")
            lab(*args, "--shell=none", "--", "/bin/sh", "-c",
                'stty raw -echo; printf "%s" "$1"; exec /bin/cat', "pane", f"tab{n}>")
        lab("new", "outside", "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        windows = json.loads(lab("session", "inspect", sid, "--json"))["windows"]
        first, second, third = [w["focused_block_id"] for w in windows]
        grid = {"cols": 91, "rows": 30, "cell_width_px": 9, "cell_height_px": 18}

        def size(bid):
            return json.loads(lab("block", "call", "size", "-b", bid))

        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Mac", prepare_selected=startup,
                 preferred_session_id=sid, startup_window_id=windows[0]["window_id"])
            if startup:
                # Only the selected tab should be open before measurement.
                # Hold replies to prove that both sibling upgrades can start
                # using their existing tickets, with no extra control round trip.
                time.sleep(.12)
                assert len(connections) == 2
                gate.clear()
            try:
                mount = send.start("saurus.watch", blocks=[first], sizes={first: grid}, prefetch_session_id=sid)
                deadline = time.monotonic() + 3
                while len(connections) < 4 and time.monotonic() < deadline:
                    time.sleep(.025)
                assert len(connections) == 4, connections
            finally:
                gate.set()
                opening.set()
            send.finish(mount)
            until(lambda m: m["type"] == "replay" and m["block_id"] == first)
            if startup:
                held = "display upgrade and control replies" if hold_opening else "control replies"
                print(f"Sibling Rex tabs opened with startup tickets while {held} were held.")
            owner = size(first)["owner"]
            assert owner
            for bid in (second, third):
                state = size(bid)
                assert not state["owner"] and not state["desired"], state
            lab("send", "-b", second, "hidden")
            time.sleep(.2)
            # A selection can be abandoned before AppKit sends a watch.
            # Refreshes must resume even if that measurement never arrives.
            send("saurus.prepare_tab", block_id=third)
            lab("session", "rename", "tabs", "retitled")
            until(lambda m: m["type"] == "state" and any(
                s["label"] == "retitled" for s in m["state"]["sessions"]))
            assert not size(third)["desired"]
            send("saurus.state")
            # Keep all server replies queued. Both the local replay and a
            # keystroke at the remote PTY must precede the first grid reply.
            gate.clear()
            timeout = threading.Timer(4, gate.set)
            timeout.start()
            try:
                send("saurus.prepare_tab", block_id=second)
                watch = send.start("saurus.watch", blocks=[first, second], interactive=second,
                                   sizes={second: grid}, prefetch_session_id=sid)
                key = send.start("block.method", block_id=second, method="write", args={"data": "X"})
                replay = until(lambda m: m["type"] == "replay" and m["block_id"] == second)
                assert b64decode(replay["data"]).count(b"tab1>hidden") == 1
                while "tab1>hiddenX" not in lab("capture", "-b", second, "--trim"):
                    assert not gate.is_set(), "first keystroke waited for the grid reply"
                    time.sleep(.02)
                assert not gate.is_set()
            finally:
                timeout.cancel()
                gate.set()
            send.finish(watch)
            assert send.finish(key)["bytes_written"] == 1
            output = until(lambda m: m["type"] == "output" and m["block_id"] == second)
            assert b64decode(output["data"]) == b"X"
            state = size(second)
            assert state["owner"] == owner and state["columns"] == grid["cols"]
            assert len(connections) == 4 and not size(third)["desired"]
            send("saurus.watch", blocks=[])
            assert not size(first)["owner"] and not size(second)["owner"]
            print("Unvisited Rex tabs kept their grids. First replay and input preceded resize replies.")


def first_visit(helper=SAURUS):
    with endpoint(REX) as lab, delayed(lab, .12) as address:
        for index in range(4):
            args = ("new", "Lab") if not index else ("window", "new", f"tab{index}", "-s", "Lab")
            lab(*args, "--shell=none", "--", "/bin/sh", "-c",
                'stty raw -echo; printf "%s" "$1"; exec /bin/cat', "pane", f"tab-{index}>")
        env = dict(lab.env, SAURUS_FIRST_VISIT=address, SAURUS_TEST_HELPER=str(Path(helper).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "firstRemoteTabVisit"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=55)
        for line in proc.stdout.splitlines():
            if line.startswith("First visit "):
                print(Path(helper).name, line, flush=True)
        assert proc.returncode == 0 and "firstRemoteTabVisit() passed" in proc.stdout, proc.stdout[:1500]


def background_output(server):
    """Stream a different session's output while measuring the foreground echo."""
    rtt = .12
    with endpoint(server) as lab, delayed(lab, rtt) as address:
        def pane(name, command):
            result = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                    "stty raw -echo; printf ready; " + command + "exec /bin/cat"))
            return result["initial_windows"][0]["block_ids"][0]

        hidden = pane("Other", r"read -r trigger; i=0; while [ $i -lt 64 ]; do "
                      r"head -c 8192 /dev/zero | tr '\000' 'X'; i=$((i+1)); sleep 0.01; "
                      "done; printf END; ")
        visible = pane("Current", "")
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe")
            for blocks in ([hidden], [hidden, visible]):
                send("saurus.watch", blocks=blocks)
                until(lambda m: m["type"] == "replay" and m["block_id"] == blocks[-1])

            def output(block):
                msg = until(lambda m: m["type"] == "output" and m["block_id"] == block)
                return b64decode(msg["data"])

            send("block.method", block_id=hidden, method="write", args={"data": "run\n"})
            chunks = bytearray(output(hidden))
            samples = []
            for key in "abcde":
                start = time.monotonic()
                req = send.start("block.method", block_id=visible, method="write", args={"data": key})
                assert output(visible) == key.encode()
                samples.append(time.monotonic() - start)
                assert send.finish(req)["bytes_written"] == 1
            while not chunks.endswith(b"END"):
                chunks.extend(output(hidden))
            assert chunks == b"X" * (64 * 8192) + b"END"
            print(f"{Path(server).name} 512 KiB in a background session, "
                  f"median foreground echo {median(samples)*1000:.0f} ms at 120 ms RTT", flush=True)
            assert median(samples) < 3 * rtt, samples


def input_during_first_mount():
    """Hold the first terminal upgrade while the original control channel works."""
    gate = threading.Event()
    sockets = []
    with endpoint(REX) as lab, delayed(
            lab, .04, connections=sockets,
            reply_gate=lambda: gate if len(sockets) > 1 else None) as address:
        job = json.loads(lab("new", "Cold", "--json", "--shell=none", "--", "/bin/sh", "-c",
                             "stty raw -echo; printf 'ready>'; exec /bin/cat"))
        sid = job["session_id"]
        bid = job["initial_windows"][0]["block_ids"][0]
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe")
            send("saurus.prepare_tab", block_id=bid)
            grid = {"cols": 87, "rows": 31, "cell_width_px": 9, "cell_height_px": 18}
            started = time.monotonic()
            watch = send.start("saurus.watch", blocks=[bid], visible_blocks=[bid],
                               prefetch_session_id=sid, sizes={bid: grid}, interactive=bid)
            keys = [send.start("block.method", session_id=sid, block_id=bid,
                               method="write", args={"data": c}) for c in "xyz"]
            try:
                while "ready>xyz" not in lab("capture", "-b", bid, "--trim"):
                    assert time.monotonic() - started < 2, "first keys waited for the display socket"
                    time.sleep(.015)
                elapsed = time.monotonic() - started
                assert len(sockets) == 2, sockets
                size = json.loads(lab("block", "call", "size", "-b", bid))
                assert size["columns"] == 87 and size["rows"] == 31 and size["owner"], size
                for key in keys:
                    assert send.finish(key)["bytes_written"] == 1
            finally:
                gate.set()
            send.finish(watch)
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            assert b64decode(replay["data"]).count(b"ready>xyz") == 1
            send("block.method", block_id=bid, method="write", args={"data": "!"})
            output = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
            assert b64decode(output["data"]) == b"!"
            print(f"Cold Rex pane received three keys within {elapsed*1000:.0f} ms while the display socket was held.")


def input_during_resume():
    """A paused data socket must not delay typing on the existing control socket."""
    gate = threading.Event()
    gate.set()
    with endpoint(REX) as lab, delayed(lab, .04, reply_gate=gate) as address:
        def create(name):
            result = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                    "stty raw -echo; printf ready; exec /bin/cat"))
            return result["session_id"], result["initial_windows"][0]["block_ids"][0]

        first, busy = create("Busy")
        window = json.loads(lab("session", "inspect", first, "--json"))["windows"][0]["window_id"]
        lab("window", "new", "other", "-s", first, "--shell=none", "--", "/bin/cat")
        second, visible = create("Visible")
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe")
            for sid, blocks in [(first, [busy]), (second, [busy, visible])]:
                send("saurus.watch", blocks=blocks, prefetch_session_id=sid)
                until(lambda m: m["type"] == "replay" and m["block_id"] == blocks[-1])

            def pause_with_log(marker):
                send("block.method", block_id=busy, method="write",
                     args={"data": "line\r\n" * 4096 + marker})
                deadline = time.monotonic() + 4
                while marker not in lab("capture", "-b", busy, "--trim"):
                    assert time.monotonic() < deadline
                    time.sleep(.02)
                time.sleep(.15)

            pause_with_log("LAST>")
            send("saurus.state")
            gate.clear()
            timeout = threading.Timer(4, gate.set)
            timeout.start()
            try:
                send("saurus.prepare_tab", block_id=busy)
                watch = send.start("saurus.watch", blocks=[busy, visible], prefetch_session_id=first)
                key = send.start("block.method", block_id=busy, method="write", args={"data": "Y"})
                while "LAST>Y" not in lab("capture", "-b", busy, "--trim"):
                    assert not gate.is_set(), "first keystroke waited for the new data channel"
                    time.sleep(.02)
                assert not gate.is_set()
            finally:
                timeout.cancel()
                gate.set()
            send.finish(watch)
            assert send.finish(key)["bytes_written"] == 1
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == busy)
            assert b64decode(replay["data"]).count(b"LAST>Y") == 1
            print("A parked Rex terminal accepted input before the data connection could reopen.")

            # A tab can move during a second pause. Its ID stays the same,
            # so restoring the pane must take the new session into account.
            send("saurus.watch", blocks=[busy, visible], prefetch_session_id=second)
            pause_with_log("MOVED>")
            send("session.transfer_window", session_id=first, window_id=window,
                 to_session_id=second, focus=True)
            state = send("saurus.state")["state"]
            assert any(s["session_id"] == second and any(w["window_id"] == window
                       for w in s["windows"]) for s in state["sessions"])
            send("saurus.watch", blocks=[busy, visible], prefetch_session_id=second,
                 sizes={busy: {"cols": 84, "rows": 24, "cell_width_px": 9, "cell_height_px": 18}})
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == busy)
            assert b"MOVED>" in b64decode(replay["data"])
            send("saurus.watch", blocks=[])
            assert not json.loads(lab("block", "call", "size", "-b", busy))["owner"]
            print("A paused tab resumed in its new session and released its grid.")


def completed_session(*, during_upgrade=False, server=REX):
    """The last line of a completed job should be ready before selection."""
    gate = threading.Event()
    gate.set()
    connections = []

    def replies():
        return gate if not during_upgrade or not gate.is_set() else None

    with endpoint(server) as lab, delayed(lab, .04, reply_gate=replies, connections=connections) as address:
        def create(name):
            info = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                  "stty raw -echo; printf ready; exec /bin/cat"))
            return info["session_id"], info["initial_windows"][0]["block_ids"][0]

        first, job = create("Agent")
        second, visible = create("Current")
        grid = {"cols": 86, "rows": 25, "cell_width_px": 9, "cell_height_px": 18}

        def owner():
            return json.loads(lab("block", "call", "size", "-b", job))["owner"]

        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe")
            for sid, blocks in [(first, [job]), (second, [job, visible])]:
                send("saurus.watch", blocks=blocks, sizes={blocks[-1]: grid}, prefetch_session_id=sid)
                until(lambda m: m["type"] == "replay" and m["block_id"] == blocks[-1])
            initial = owner()
            opened = len(connections)

            def report(state, text=""):
                send("block.method", block_id=job, method="write",
                     args={"data": text + "\x1b]7501;state=" + state + ":app=codex\x07"})
                until(lambda m: m["type"] == "state" and any(
                    b["block_id"] == job and b.get("state") == state
                    for s in m["state"]["sessions"] for w in s["windows"]
                    for layer in w["layers"] for b in layer["blocks"]))

            report("working")
            if during_upgrade:
                gate.clear()
            report("done", "background\r\n" * 2048 + "FINISHED>")
            deadline = time.monotonic() + 3
            while len(connections) == opened and time.monotonic() < deadline:
                time.sleep(.015)
            assert len(connections) == opened + 1, "no data connection prepared on completion"
            time.sleep(.25)
            # Exercise the boundary between saved and subsequent PTY bytes.
            send("block.method", block_id=job, method="write", args={"data": "late"})
            time.sleep(.15)
            send("saurus.state")
            assert initial and owner() == initial
            timeout = threading.Timer(3, gate.set)
            gate.clear()
            timeout.start()
            try:
                send("saurus.prepare_tab", block_id=job)
                watch = send.start("saurus.watch", blocks=[job, visible], prefetch_session_id=first)
                key = send.start("block.method", block_id=job, method="write", args={"data": "X"})
                if not during_upgrade:
                    replay = until(lambda m: m["type"] == "replay" and m["block_id"] == job)
                    assert b64decode(replay["data"]).count(b"FINISHED>late") == 1
                while "FINISHED>lateX" not in lab("capture", "-b", job, "--trim"):
                    assert not gate.is_set(), "input waited on downstream traffic"
                    time.sleep(.015)
                assert not gate.is_set(), "replay needed a round trip"
            finally:
                timeout.cancel()
                gate.set()
            send.finish(watch)
            assert send.finish(key)["bytes_written"] == 1
            if during_upgrade:
                replay = until(lambda m: m["type"] == "replay" and m["block_id"] == job)
                assert b64decode(replay["data"]).count(b"FINISHED>lateX") == 1
            else:
                echo = until(lambda m: m["type"] == "output" and m["block_id"] == job
                             and b"X" in b64decode(m["data"]))
                assert b64decode(echo["data"]) == b"X"
            assert owner() == initial and len(connections) == opened + 1
            send("saurus.watch", blocks=[])
            assert not owner()
            if during_upgrade:
                print("The selected Rex pane reused its pending connection and accepted input during the upgrade.")
            else:
                print("Completed Rex pane restored once and accepted input while all replies were held.")


def return_visits(server):
    with endpoint(server) as lab, delayed(lab, .12) as address:
        for index in range(12):
            name = f"Session{index // 3}"
            args = ("new", name) if index % 3 == 0 else ("window", "new", f"tab{index}", "-s", name)
            lab(*args, "--shell=none", "--", "/bin/sh", "-c",
                'stty raw -echo; printf "%s" "$1"; exec /bin/cat', "pane", f"tab-{index}>")
        env = dict(lab.env, SAURUS_RETURN_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "returnToVisitedTerminals"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=65)
        for line in proc.stdout.splitlines():
            if line.startswith("Visited "):
                print(Path(server).name, line, flush=True)
        assert proc.returncode == 0 and "returnToVisitedTerminals() passed" in proc.stdout, proc.stdout[-1800:]


def divider_drag(server):
    with endpoint(server) as lab, delayed(lab, .12) as address:
        shell = ["--json", "--shell=none", "--", "/bin/sh", "-c",
                 "stty raw -echo; printf 'ready>'; exec /bin/cat"]
        first = json.loads(lab("new", "drag", *shell))["initial_windows"][0]["block_ids"][0]
        second = json.loads(lab("split", "--split", "right", "-b", first, *shell))["block_ids"][0]
        env = dict(lab.env, SAURUS_DRAG_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "remoteDividerDrag"],
                             env=env, cwd=ROOT, text=True, timeout=40,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for line in run.stdout.splitlines():
            if line.startswith(("Divider ", "Split shortcuts ")):
                print(Path(server).name, line, flush=True)
        assert run.returncode == 0 and "remoteDividerDrag() passed" in run.stdout, run.stdout[-1800:]
        assert lab("capture", "-b", first, "--trim").strip() == "ready>echo-testac"
        assert lab("capture", "-b", second, "--trim").strip() == "ready>bd"
        session = json.loads(lab("session", "inspect", "drag", "--json"))
        assert session["windows"][0]["focused_block_id"] == second
        assert not session["windows"][0].get("zoomed_block_id")
        assert not session["windows"][0].get("tiled_zoomed_block_id")
        assert session["windows"][0]["layers"][0]["layout"]["split"]["ratio"] == .5


def split_switch(server):
    with endpoint(server) as lab, delayed(lab, .12) as address:
        for name in ("first", "second"):
            for index in range(4):
                args = ("new", name) if not index else ("split", "-s", name)
                lab(*args, "--shell=none", "--", "/bin/sh", "-c",
                    'stty raw -echo; printf "%s" "$1"; exec /bin/cat', "pane", f"{name}-pane-{index}")
        env = dict(lab.env, SAURUS_SPLIT_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "remoteSplitSwitch"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=65)
        for line in proc.stdout.splitlines():
            if line.startswith("Split "):
                print(Path(server).name, line, flush=True)
        assert proc.returncode == 0 and "remoteSplitSwitch() passed" in proc.stdout, proc.stdout[-2000:]


def fullscreen(server, *, after_attach=False, split_focus=False):
    # Keep a larger client attached. A TUI emits full-width colored rows, then
    # scrolls only its table body. One wrapped cell corrupts all following rows.
    with endpoint(server) as lab, delayed(lab, .17) as address:
        app = lab.home / "table.py"
        app.write_text(r"""
import os, sys, time, tty
tty.setraw(0)
def emit(v):
    os.write(1, v.encode())
def wait(key):
    while os.read(0, 1) != key:
        pass
def row(i):
    return "\033[48;2;21;21;21m" + ("item " + str(i)).ljust(w, ".") + "\033[0m"
emit("ready")
wait(b"g")
# Save the column just after TABLE before the second viewer joins.
# The header's dimensions depend on restoring it after the handoff.
emit("\033cprimary>\033[?1049h\033[?1003h\033[?1006h\033[?25l\033[1;6H\0337\033[HTABLE")
if sys.argv[1] == "split":
    wait(b"b")
    emit(f" BACKGROUND {os.get_terminal_size().columns}")
wait(b"s")
# A program launched after attaching can receive its first redraw key
# before the foreground viewer has finished negotiating a different size.
deadline = time.monotonic() + 2
while os.get_terminal_size().columns == 143 and time.monotonic() < deadline:
    time.sleep(.01)
w, h = os.get_terminal_size()
emit(f"\033[2J\0338 {w}x{h}\033[HTABLE\033[2;{h-1}r")
for i in range(1, h-1):
    emit(f"\033[{i+1};1H" + row(i))
for i in range(h-1, h+19):
    emit(f"\033[?2026h\033[{h-1};1H\n\033[2K" + row(i) + "\033[?2026l")
emit(f"\033[r\033[{h};1HDONE")
wait(b"q")
emit("\033[?1003l\033[?1006l\033[?25h\033[?1049lexit")
wait(b"x")
""")
        lab("new", "table", "--shell=none", "--", sys.executable, str(app), "split" if split_focus else "single")
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        if split_focus:
            lab("split", "-s", "table", "--shell=none", "--", "/bin/cat")
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env) as (owner, until):
            owner("saurus.subscribe", label="First screen")
            owner("block.method", block_id=bid, method="resize", args={"cols": 143, "rows": 36})
            owner("saurus.watch", blocks=[bid])

            def displayed(marker):
                data = b""
                while marker not in data:
                    data += b64decode(until(lambda m: m["type"] in ("replay", "output"))["data"])

            displayed(b"ready")
            if not after_attach:
                owner("block.method", block_id=bid, method="write", args={"data": "g"})
                displayed(b"TABLE")
            env = dict(lab.env, SAURUS_REDRAW_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
            if after_attach:
                env["SAURUS_LATE_TUI"] = "1"
            if split_focus:
                env["SAURUS_SPLIT_TUI"] = bid
            proc = subprocess.run(["swift", "test", "--skip-build", "--filter", "remoteFullScreenRedraw"],
                                  cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=45)
            for line in proc.stdout.splitlines():
                if line.startswith("Full screen"):
                    label = "Split focus" if split_focus else "After attach" if after_attach else "Full screen"
                    print(Path(server).name, label,
                          line.removeprefix("Full screen "), flush=True)
            assert proc.returncode == 0 and "remoteFullScreenRedraw() passed" in proc.stdout, proc.stdout[-1700:]


if __name__ == "__main__":
    check()
    input_during_path_lookup()
    many_sessions(count=1)
    many_sessions()
    many_sessions(restore=True)
    ordered_input()
    ordered_resizes()
    input_during_divider_move()
    input_during_focus()
    input_during_focus(fullscreen=True)
    input_during_handoff()
    recover_stream()
    prefetch_input()
    prefetch_input(startup=True)
    prefetch_input(startup=True, hold_opening=True)
    input_during_first_mount()
    input_during_resume()
    completed_session()
    completed_session(during_upgrade=True)
    first_visit()
    for server in (REX, SAURUS):
        startup_split(server)
        if server == REX:
            startup_split(server, early=True)
        forwarded_input(server)
        replay_boundaries(server)
        desktop(server)
        desktop(server, redraw=True)
        desktop(server, take=True)
        first_wheel(server)
        handoff(server)
        fullscreen(server)
        fullscreen(server, after_attach=True)
        fullscreen(server, after_attach=True, split_focus=True)
        split_switch(server)
        divider_drag(server)
        return_visits(server)
        background_output(server)
