"""Measure only bytes sent over disposable lab sockets. No terminal contents are logged."""
import argparse
import errno
from base64 import b64decode
from contextlib import ExitStack
import json
from pathlib import Path
import socket
import threading
import time

from check_remote_latency import completed_session, delayed
from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint
from reverse import bridge


class Meter:
    def __init__(self):
        self.peers = set()
        self.streams = set()
        self.data_bytes = 0
        self.total = 0
        self.lock = threading.Lock()

    def accept(self, client):
        # macOS LOCAL_PEERPID on the fixture's own Unix socket.
        try:
            peer = client.getsockopt(0, 2)
        except OSError as error:
            # A speculative display can be cancelled before accept().
            # Keep accepting the next control and terminal connections.
            if error.errno == errno.ENOTCONN:
                return
            raise
        with self.lock:
            self.peers.add(peer)

    def __contains__(self, pid):
        with self.lock:
            return pid in self.peers

    @property
    def bytes(self):
        with self.lock:
            return self.total

    def open_data(self, client):
        with self.lock:
            self.streams.add(client)

    def close_data(self, client):
        with self.lock:
            self.streams.discard(client)

    def data(self):
        with self.lock:
            return self.streams.copy(), self.data_bytes

    def record(self, client, size):
        with self.lock:
            self.total += size
            if client in self.streams:
                self.data_bytes += size


def metered_profile(stack, lab, primary, address):
    if primary:
        # Isolate desktop discovery from the test's own unmetered CLI calls.
        def local(*args):
            return lab(*args)
        root = lab.home / "client"
        root.mkdir()
        (root / "server.sock").symlink_to(address.removeprefix("unix://"))
        (root / "init.lua").touch()
        local.home, local.address = root, address
        local.env = {k: v.replace(str(lab.home), str(root)) for k, v in lab.env.items()}
    else:
        local = stack.enter_context(endpoint(SAURUS))
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        local("api", "call", "hosts.put",
              json.dumps({"host": {"label": "Metered", "endpoints": [address]}}))
    return local


def measured(server, reference):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        meter = Meter()
        address = stack.enter_context(delayed(lab, 0, meter=meter))
        local = metered_profile(stack, lab, reference, address)

        def create(name):
            # The unmetered CLI checks the marker even while the client is idle.
            script = (r"stty -echo; while read -r id; do i=0; while [ $i -lt 64 ]; do "
                      r"head -c 8192 /dev/zero | tr '\000' 'X'; i=$((i+1)); sleep 0.01; "
                      r'''done; printf '\r\nDONE-%s\r\n' "$id"; done''')
            result = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c", script))
            return result["session_id"], result["initial_windows"][0]["block_ids"][0]

        other, first = create("Other")
        current, second = create("Current")
        client = stack.enter_context(desktop(
            local, reference, relay_pids=meter, fresh=reference, test_actions=reference))

        def attached():
            return any((row.get("info") or {}).get("kind") == "app"
                       and {other, current}.issubset(row.get("session_ids") or [])
                       for row in json.loads(lab("client", "ls", "--json"))["clients"])

        wait_for("attached", attached)

        def owner(block):
            return json.loads(lab("block", "call", "size", "-b", block))["owner"]

        def select(sid, block):
            local("-C", client, "do", "session.select", "session_id=" + sid)
            wait_for("sizing selected terminal", lambda: owner(block))
            time.sleep(.5)

        def burst(tag):
            start = meter.bytes
            lab("send", "-b", first, "--submit", tag)
            wait_for("output completed", lambda: "DONE-" + tag in lab("capture", "-b", first, "--trim"))
            time.sleep(.25)
            return meter.bytes - start

        select(other, first)
        initial = owner(first)
        visible = burst("active")
        active_streams, delivered = meter.data()
        select(current, second)
        hidden_streams, before = meter.data()
        inactive = burst("hidden")
        _, after = meter.data()
        if server == REX:
            assert delivered >= 512 * 1024, "missing active data stream"
            assert len(active_streams) == len(hidden_streams) == 1 and active_streams.isdisjoint(hidden_streams), (
                "old data stream still open", len(active_streams), len(hidden_streams))
            assert after == before, ("terminal bytes while hidden", after - before)
        assert owner(first) == initial
        select(other, first)
        again = burst("returned")
        print(f"{'Rex' if reference else 'Saurus'} on {Path(server).name}: "
              f"active {visible}, hidden {inactive}, returned {again} bytes", flush=True)
        assert min(visible, again) >= 512 * 1024, (visible, again)
        # Allow for desktop state and process events, framing and in-flight output.
        assert inactive < 64 * 1024, inactive
        if not reference:
            select(current, second)
            assert burst("parked") < 64 * 1024
            assert owner(first) == initial
            local("-C", client, "do", "client.tab.goto", "index=1")
            wait_for("release of both parked and active grids on host switch",
                     lambda: not owner(first) and not owner(second))


def unopened_tabs(reference):
    """Exercise a late sibling beyond the original 16-pane preview limit."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = Meter()
        address = stack.enter_context(delayed(lab, 0, meter=meter))
        local = metered_profile(stack, lab, True, address)
        session = json.loads(lab("new", "Work", "--json", "--shell=none", "--", "/bin/cat"))
        sid = session["session_id"]
        first = session["initial_windows"][0]
        for i in range(2, 65):
            last = json.loads(lab("window", "new", f"Job-{i}", "-s", sid, "--json",
                                  "--focus=false", "--shell=none", "--", "/bin/cat"))
        target = last["block_ids"][0]

        def layout():
            return [w["window_id"] for w in json.loads(lab("session", "inspect", sid, "--json"))["windows"]]

        def grid(block):
            return json.loads(lab("block", "call", "size", "-b", block))

        original = layout()
        assert len(original) == 64 and original[-1] == last["window_id"]
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))
        wait_for("foreground grid", lambda: grid(first["block_ids"][0]).get("desired"))
        wait_for("all 64 streams", lambda: len(meter.data()[0]) == len(original), seconds=15)
        assert not grid(target).get("desired")
        time.sleep(.4)
        before = meter.data()[1]
        lab("send", "-b", target, "last-job")
        wait_for("hidden write", lambda: "last-job" in lab("capture", "-b", target, "--trim"))
        wait_for("data delivered", lambda: meter.data()[1] > before)
        time.sleep(.3)
        local("-C", client, "do", "client.tab.close_others")
        time.sleep(1)
        assert original == layout() and not grid(target).get("desired")
        print("Rex" if reference else "Saurus", "kept all 64 tabs after output in the final unseen pane.")


def native_terminal_bytes():
    """Receive identical PTY bytes on a legacy and a current subscription."""
    with endpoint(SAURUS) as lab:
        # Include NULs, arbitrary high bytes, ANSI colors and split Unicode.
        pattern = bytes(range(32, 256)) + b"\x00\x1b[38;2;22;33;44m" + ("output ☕🌐" * 60).encode() + b"\x1b[0m\r\n"
        data = (pattern * (1 + 524288 // len(pattern)))[:524288]
        (lab.home / "out.bin").write_bytes(data)
        script = ('stty raw -echo; printf ready; for pass in 1 2; do '
                  '/bin/dd bs=1 count=1 of=/dev/null 2>/dev/null; /bin/cat "$HOME/out.bin"; done; exec /bin/cat')
        row = json.loads(lab("new", "echo", "--json", "--shell=none", "--", "/bin/sh", "-c", script))
        bid = row["initial_windows"][0]["block_ids"][0]
        wait_for("raw mode", lambda: "ready" in lab("capture", "-b", bid, "--trim"))
        meter = Meter()
        with delayed(lab, .02, meter=meter) as address, bridge(
            [SAURUS, "-S", address, "--autostart=false"], lab.env
        ) as (send, until):
            def read(kind):
                msg = until(lambda m: m["type"] == kind and m["block_id"] == bid)
                return b64decode(msg["data"])

            def receive(**options):
                send("saurus.subscribe", label="Output", state_deltas=True, **options)
                send("saurus.watch", blocks=[bid])
                assert read("replay")
                before = meter.bytes
                send("block.method", block_id=bid, method="write", args={"data": "X"})
                received = bytearray()
                while len(received) < len(data):
                    received.extend(read("output"))
                assert received == data
                size = meter.bytes - before
                send("saurus.watch", blocks=[])
                return size

            legacy = receive(terminal_frames=0)
            current = receive()
            assert legacy >= len(data) * 4 // 3
            assert len(data) < current < legacy * .8, (current, legacy)
            print(f"Native output matched {len(data)} PTY bytes. JSON used {legacy} bytes, binary used {current}.")


def replace_reference_display(server):
    """Drop only the client side of a live Rex Mac display twice."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        meter, stranded, opened = Meter(), {}, []
        address = stack.enter_context(delayed(
            lab, .04, meter=meter, connections=opened, stranded=stranded))
        local = metered_profile(stack, lab, True, address)
        row = json.loads(lab("new", "Live", "--json", "--shell=none", "--", "/bin/sh", "-c",
                             "stty raw -echo; printf 'ready>'; exec /bin/cat"))
        bid = row["initial_windows"][0]["block_ids"][0]

        def owner():
            return json.loads(lab("block", "call", "size", "-b", bid))["owner"]

        stack.enter_context(desktop(local, True, relay_pids=meter, fresh=True, test_actions=True))
        initial = wait_for("display owner", owner)
        wait_for("mounted terminal", lambda: len(meter.data()[0]) == 1)
        time.sleep(.5)
        for char in ("Y", "Z"):
            active, before = meter.data()
            original, = active
            count = len(opened)
            stranded[original] = threading.Event()
            original.shutdown(socket.SHUT_RDWR)
            assert stranded[original].wait(3), "server kept the old connection"
            wait_for("replacement", lambda: len(meter.data()[0] - active) == 1)
            time.sleep(.2)
            delivered = meter.data()[1]
            # A greeting, ping and HTTP upgrade fit well below the size
            # of a new Ghostty snapshot. A retry needs a second dial.
            assert 0 < delivered - before < 1024 and len(opened) == count + 1
            assert owner() == initial
            lab("send", "-b", bid, char * 256)
            wait_for("echo after replacement", lambda: meter.data()[1] >= delivered + 256)
            # Meter.record runs on arrival at the relay, before delivery.
            time.sleep(.18)
        print(f"Rex Mac replaced two live displays on {Path(server).name} without a fresh snapshot.")


def dropped_display(*, lose_frame=False, retire=False, half_open=False):
    """Interrupt just one pane, holding the replacement while both PTYs receive keys."""
    meter = Meter()
    opened = []
    stranded = {}
    gate = threading.Event()
    initial = threading.Event()
    initial.set()
    gate.set()

    def gate_for_connection():
        if not gate.is_set():
            return gate
        return initial if lose_frame else None

    with endpoint(REX) as lab, delayed(
        lab, .04, meter=meter, connections=opened, reply_gate=gate_for_connection, stranded=stranded
    ) as address:
        command = ["--shell=none", "--", "/bin/sh", "-c", "stty raw -echo; printf 'ready>'; exec /bin/cat"]
        info = json.loads(lab("new", "Loss", "--json", *command))
        first = info["initial_windows"][0]["block_ids"][0]
        lab("split", "-b", first, *command)
        second, = [b["block_id"] for b in json.loads(lab("block", "ls", "--json"))["blocks"]
                   if b["block_id"] != first]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            def read(bid, kind):
                return b64decode(until(lambda m: m["type"] == kind and m["block_id"] == bid)["data"])

            def write(bid, key):
                assert send("block.method", block_id=bid, method="write", args={"data": key})["bytes_written"] == 1

            send("saurus.subscribe", label="Display loss")
            grid = {"cols": 86, "rows": 25, "cell_width_px": 9, "cell_height_px": 18}
            send("saurus.watch", blocks=[first], sizes={first: grid})
            assert b"ready>" in read(first, "replay")
            original, = meter.data()[0]
            send("saurus.watch", blocks=[first, second], sizes={second: grid})
            assert b"ready>" in read(second, "replay")
            sibling, = meter.data()[0] - {original}
            owner = json.loads(lab("block", "call", "size", "-b", first))["owner"]
            before = len(opened)
            gate.clear()
            try:
                if lose_frame:
                    # The server sent a byte the client never saw. A suffix
                    # would leave a hole, so demand a fresh snapshot.
                    initial.clear()
                    baseline = meter.data()[1]
                    lab("send", "-b", first, "!")
                    wait_for("held server output", lambda: meter.data()[1] > baseline)
                if half_open:
                    stranded[original] = threading.Event()
                original.shutdown(socket.SHUT_RDWR)
                initial.set()
                wait_for("lost display socket", lambda: original not in meter.data()[0])
                write(second, "x")
                assert read(second, "output") == b"x"
                wait_for("replacement display socket", lambda: len(meter.data()[0]) == 2)
                if retire:
                    # A tab switch while the upgrade waits must cancel the dial.
                    send("saurus.watch", blocks=[second])
                    wait_for("cancelled upgrade", lambda: meter.data()[0] == {sibling}, seconds=2)
                    write(second, "z")
                    assert read(second, "output") == b"z"
                    assert not json.loads(lab("block", "call", "size", "-b", first))["owner"]
                    print("Retiring the dropped display cancelled its pending upgrade and released its grid.")
                    return
                if half_open:
                    # The old server socket has received no EOF. Let the
                    # replacement claim it before sending any new PTY bytes.
                    assert not stranded[original].is_set()
                    gate.set()
                    assert stranded[original].wait(3), "old display never retired"
                write(first, "y")
                expected = "ready>!y" if lose_frame else "ready>y"
                wait_for("input during reconnect", lambda: expected in lab("capture", "-b", first, "--trim"))
                write(second, "z")
                assert read(second, "output") == b"z"
            finally:
                initial.set()
                gate.set()
            if lose_frame:
                assert read(first, "replay").count(expected.encode()) == 1
            else:
                assert read(first, "output") == b"y"
            write(first, "!")
            assert read(first, "output") == b"!"
            assert sibling in meter.data()[0] and len(opened) == before + 1 + int(lose_frame)
            assert owner and all(json.loads(lab("block", "call", "size", "-b", bid))["owner"] == owner
                                 for bid in (first, second))
            recovery = "a snapshot" if lose_frame else "only missing output"
            kind = "a half-open" if half_open else "an interrupted"
            print(f"Recovered {kind} Rex display with {recovery}. Both panes kept input and size ownership.")


def parked_input(server=REX):
    """A late paste may target a parked tab while the current one stays interactive."""
    meter = Meter()
    gate = threading.Event()
    gate.set()
    with endpoint(server) as lab, delayed(
        lab, .04, meter=meter, reply_gate=lambda: None if gate.is_set() else gate
    ) as address:
        def create(name):
            info = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                  "stty raw -echo; printf 'prompt>'; exec /bin/cat"))
            return info["session_id"], info["initial_windows"][0]["block_ids"][0]

        first, paste = create("Paste")
        second, current = create("Current")
        grid = {"cols": 86, "rows": 25, "cell_width_px": 9, "cell_height_px": 18}
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            def watch(sid, visible, blocks, **extra):
                return send.start("saurus.watch", blocks=blocks, visible_blocks=[visible],
                                  prefetch_session_id=sid, notify_paused=True, **extra)

            def read(bid, kind="replay"):
                return b64decode(until(lambda m: m["type"] == kind and m["block_id"] == bid)["data"])

            def write(bid, value):
                result = send("block.method", block_id=bid, method="write", args={"data": value})
                assert result["bytes_written"] == len(value)

            both = [paste, current]
            for sid, bid, blocks in [(first, paste, [paste]), (second, current, both)]:
                send.finish(watch(sid, bid, blocks, sizes={bid: grid}))
                assert b"prompt>" in read(bid)
            wait_for("one active data socket", lambda: len(meter.data()[0]) == 1)
            initial = meter.data()
            lab("send", "-b", paste, "hidden")
            wait_for("independent output", lambda: "hidden" in lab("capture", "-b", paste, "--trim"))
            assert meter.data() == initial
            gate.clear()
            try:
                write(paste, "/tmp/example.png")
                wait_for("requested snapshot", lambda: len(meter.data()[0]) == 2)
                write(current, "foreground")
                assert read(current, "output") == b"foreground"
            finally:
                gate.set()
            until(lambda m: m["type"] == "saurus.background_output" and m["block_id"] == paste)
            assert read(paste).count(b"hidden/tmp/example.png") == 1
            send.finish(watch(first, paste, both))
            write(paste, "!")
            assert read(paste, "output") == b"!"
            send.finish(watch(second, current, both))
            assert b"foreground" in read(current)

            # Retire the target while its next upgrade is held. No late
            # ticket or snapshot may replace the current view or its owner.
            gate.clear()
            try:
                write(paste, "next")
                wait_for("second requested snapshot", lambda: len(meter.data()[0]) == 2)
                send.finish(watch(second, current, [current]))
                assert not json.loads(lab("block", "call", "size", "-b", paste))["owner"]
            finally:
                gate.set()
            wait_for("discard of retired snapshot", lambda: len(meter.data()[0]) == 1)
            write(current, "?")
            assert read(current, "output") == b"?"
            print("A hidden paste refreshed only its target, preserved foreground input and cancelled on eviction.")


def completed_history(server):
    """A long finished log must stay on the server until its tab is selected."""
    meter = Meter()
    with endpoint(server) as lab, delayed(lab, 0, meter=meter) as address:
        def create(name, command):
            info = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                  "stty raw -echo; printf ready; " + command + "exec /bin/cat"))
            return info["session_id"], info["initial_windows"][0]["block_ids"][0]

        sid, job = create("Job", r"read -r start; printf '\033]7501;state=working:app=codex\007'; "
                          r"sleep .15; /usr/bin/yes 'a line of background output' | head -n 20000; "
                          r"printf 'DONE>\033]7501;state=done:app=codex\007'; ")
        other, visible = create("Current", "")
        grid = {"cols": 86, "rows": 25, "cell_width_px": 9, "cell_height_px": 18}
        with bridge([SAURUS, "-S", address], lab.env) as (send, until):
            send("saurus.subscribe", completion_previews=True)
            for session, blocks in [(sid, [job]), (other, [job, visible])]:
                send("saurus.watch", blocks=blocks, sizes={blocks[-1]: grid}, prefetch_session_id=session,
                     defer_background=server == SAURUS, notify_paused=True)
                until(lambda m: m["type"] == "replay" and m["block_id"] == blocks[-1])
            # Start the job independently. A paste from the desktop would
            # cause its own immediate echo before the job reports completion.
            lab("send", "-b", job, "x\n")
            until(lambda m: m["type"] == "state" and any(
                b["block_id"] == job and b.get("state") == "done" for s in m["state"]["sessions"]
                for w in s["windows"] for layer in w["layers"] for b in layer["blocks"]))
            reported = meter.bytes
            time.sleep(.4)
            finished = meter.bytes
            if server != SAURUS:
                send("saurus.prepare_tab", block_id=job)
            send("saurus.watch", blocks=[job, visible], prefetch_session_id=sid)
            replay = until(lambda m: m["type"] in ("replay", "saurus.completion_preview") and m["block_id"] == job)
            assert replay["type"] == "replay"
            assert b64decode(replay["data"]).count(b"DONE>") == 1
            assert finished - reported < 64 * 1024 and meter.bytes - finished > 512 * 1024
            print(f"20,000-line {Path(server).name} job, {finished - reported} bytes after completion and "
                  f"{meter.bytes - finished} bytes on selection.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also measure a private Rex.app")
    parser.add_argument("--large", action="store_true", help="also check 64 tabs in the selected session")
    parser.add_argument("--preview-server", help="check background previews only, using this Rex executable")
    args = parser.parse_args()
    if args.preview_server:
        parked_input(args.preview_server)
        completed_history(args.preview_server)
        for pending in (False, True):
            completed_session(server=args.preview_server, during_upgrade=pending)
        raise SystemExit(0)
    if args.large:
        if args.reference:
            unopened_tabs(True)
        unopened_tabs(False)
    if args.reference:
        measured(REX, True)
    native_terminal_bytes()
    for executable in (REX, SAURUS):
        measured(executable, False)
        if args.reference:
            replace_reference_display(executable)
    dropped_display()
    dropped_display(lose_frame=True)
    dropped_display(retire=True)
    dropped_display(half_open=True)
    parked_input()
    for executable in (REX, SAURUS):
        completed_history(executable)
