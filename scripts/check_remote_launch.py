"""Measure the desktop bridge opening shells on a private, delayed Rex server."""

import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge


def check(helper, rtt=.120, repeats=3):
    grid = {"cols": 87, "rows": 31, "cell_width_px": 9, "cell_height_px": 18}
    samples = {"session.new_window": [], "session.new_split": [], "session.create": []}
    with endpoint(REX) as lab, delayed(lab, rtt) as address:
        first = json.loads(lab("new", "start", "--json", "--shell=none", "--", "/bin/cat"))
        sid = first["session_id"]
        bid = first["initial_windows"][0]["block_ids"][0]
        known = [bid]
        with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe")
            until(lambda m: m["type"] == "state")
            send("saurus.watch", blocks=known, visible_blocks=known, prefetch_session_id=sid,
                 sizes={bid: grid}, interactive=bid, notify_paused=True)
            until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            for iteration in range(repeats):
                for method, timings in samples.items():
                    # Let the previous shell settle before starting the next timer.
                    time.sleep(4 * rtt)
                    marker = f"{method[8:]}-{iteration}>"
                    command = ["/bin/sh", "-c", f"stty raw -echo; printf '{marker}'; exec /bin/cat"]
                    options = dict(shell="none", login=False, cwd=str(lab.home), command=command)
                    layout = dict(block=dict(flavor="com.superlogical.terminal.shell", options=options))
                    args = {
                        "session.new_window": dict(session_id=sid, layout=layout, focus=True),
                        "session.new_split": dict(anchor_id=bid, direction="horizontal", ratio=.5,
                                                  side="after", focus=True, layout=layout),
                        "session.create": dict(label=f"session{iteration}", initial_windows=[dict(layout=layout)]),
                    }[method]
                    start = time.monotonic()
                    result = send(method, **args)
                    reply = time.monotonic()
                    new = result["block_id"]
                    assert new and new not in known
                    if method == "session.create":
                        sid = result["session_id"]

                    def created(m):
                        if m["type"] != "state":
                            return None
                        return next((block for session in m["state"]["sessions"] if session["session_id"] == sid
                                     for window in session["windows"] for layer in window["layers"]
                                     for block in layer["blocks"] if block["block_id"] == new), None)

                    block = created(until(created))
                    visible = time.monotonic()
                    assert Path(block["cwd"]).resolve() == lab.home.resolve(), block
                    showing = [bid, new] if method == "session.new_split" else [new]
                    known.append(new)
                    watch = send.start("saurus.watch", blocks=known, visible_blocks=showing,
                                       prefetch_session_id=sid, sizes={new: grid}, interactive=new,
                                       notify_paused=True)
                    key = send.start("block.method", session_id=sid, block_id=new,
                                     method="write", args={"data": "xy!"})
                    # Read the echo before waiting for the acknowledgement.
                    data = b64decode(until(lambda m: m["type"] == "replay" and m["block_id"] == new)["data"])
                    while b"xy!" not in data:
                        data += b64decode(until(lambda m: m["type"] == "output" and m["block_id"] == new)["data"])
                    echo = time.monotonic()
                    assert data.count(marker.encode()) == 1 and data.count(b"xy!") == 1, data[-180:]
                    assert send.finish(key)["bytes_written"] == 3
                    send.finish(watch)
                    size = json.loads(lab("block", "call", "size", "-b", new))
                    assert size["owner"] and size["columns"] == 87 and size["rows"] == 31, size
                    timings.append(tuple(round(1000 * (t - start)) for t in (reply, visible, echo)))
                    bid = new
    for method, timings in samples.items():
        times = [median(series) for series in zip(*timings)]
        print(f"{Path(helper).name} {method} median ms for reply, layout and echo {times}, runs {timings}")


def native(server):
    """Exercise key-down, repeat and release through the native view."""
    with endpoint(server) as lab, delayed(lab, .120) as address:
        setup = "stty raw -echo; printf 'lab>'; exec /bin/cat"
        (lab.home / ".zshrc").write_text(setup + "\n")
        lab("new", "test", "--shell=none", "--", "/bin/sh", "-c", setup)
        env = dict(lab.env, SAURUS_EARLY_INPUT=address, SAURUS_TEST_HELPER=os.path.abspath(SAURUS))
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "remoteLaunchTyping"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
        assert run.returncode == 0 and "remoteLaunchTyping() passed" in run.stdout, run.stdout[-2000:]
        startup = [line for line in run.stdout.splitlines() if line.startswith("Connecting to initial prompt ")]
        assert len(startup) == 1, run.stdout[-1200:]
        print(Path(server).name, startup[0], flush=True)
        measurements = [line for line in run.stdout.splitlines() if line.startswith("New terminal ")]
        assert len(measurements) == 3, run.stdout[-1200:]
        for line in measurements:
            print(Path(server).name, line, flush=True)
        sessions = json.loads(lab("ls", "--json"))["sessions"]
        blocks = [block for s in sessions
                  for block in json.loads(lab("block", "ls", "-s", s["session_id"], "--json"))["blocks"]]
        screens = [lab("capture", "-b", b["block_id"], "--trim").strip() for b in blocks]
        assert all("lab>" in s for s in screens), screens
        assert sorted(s.split("lab>")[-1] for s in screens) == ["aaệ", "aaệaệ", "aaệaệ", "aệ"], screens
        print(f"{Path(server).name} delivered the first keys to the intended panes across launches and tab switches.")


def fullscreen(server):
    """A second viewer takes the new terminal before its first measured watch."""
    with endpoint(server) as lab, delayed(lab, .080) as address:
        sid = json.loads(lab("new", "start", "--json", "--shell=none", "--", "/bin/cat"))["session_id"]
        cmd = [SAURUS, "-S", address, "--autostart=false"]
        other = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env) as (send, until), bridge(other, lab.env, raw=True) as (second, _):
            send("saurus.subscribe")
            until(lambda m: m["type"] == "state")
            owner = second("session.attach", session_id=sid)["client_id"]
            script = r"stty raw -echo; printf '\033[?1049h\033[2J\033[HGRID>'; exec /bin/cat"
            options = dict(shell="none", login=False, command=["/bin/sh", "-c", script])
            layout = dict(block=dict(flavor="com.superlogical.terminal.shell", options=options))
            bid = send("session.new_window", session_id=sid, focus=True, layout=layout)["block_id"]
            until(lambda m: m["type"] == "state" and any(
                w.get("focused_block_id") == bid for s in m["state"]["sessions"] for w in s["windows"]))
            pane = dict(session_id=sid, block_id=bid)
            second("session.own_block", session_id=sid, block_ids=[bid], mode="take")
            second("block.method", **pane, method="resize",
                   args=dict(columns=143, rows=36, cell_width_px=10, cell_height_px=20))
            assert second("block.method", **pane, method="modes", args={})["screen"] == "alternate"
            assert second("block.method", **pane, method="size", args={})["owner"] == owner
            grid = dict(cols=87, rows=31, cell_width_px=9, cell_height_px=18)
            mount = send.start("saurus.watch", prefetch_session_id=sid, blocks=[bid],
                               visible_blocks=[bid], interactive=bid, sizes={bid: grid})
            key = send.start("block.method", **pane, method="write", args={"data": "abc"})
            replay = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
            data = b64decode(replay["data"])
            send.finish(mount)
            assert send.finish(key)["bytes_written"] == 3
            final = second("block.method", **pane, method="size", args={})
            assert final["owner"] != owner and final["columns"] == 87 and final["rows"] == 31, final
            send("block.method", **pane, method="write", args={"data": "!"})
            while b"!" not in data:
                msg = until(lambda m: m["type"] in ("replay", "output") and m["block_id"] == bid)
                assert msg["type"] == "output", "a provisional screen reached the desktop"
                data += b64decode(msg["data"])
            assert data.count(b"GRID>") == data.count(b"abc") == 1, data[-200:]
            assert lab("capture", "-b", bid, "--trim").strip() == "GRID>abc!"
            print(f"{Path(server).name} handed off a new full-screen tab at 87x31 with one replay and one echo.")


def packaged_restore():
    """Restore a saved session, then reconnect after another tab took focus."""
    connections = []
    with endpoint(SAURUS) as local, endpoint(REX) as lab, ExitStack() as link:
        address = link.enter_context(delayed(lab, .120, connections=connections))
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        spec = json.dumps({"host": {"label": "Delay", "endpoints": [address]}})
        host = json.loads(local("api", "call", "hosts.put", spec))["host"]["id"]

        def shell(label):
            result = json.loads(lab("new", label, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                    "stty raw -echo; printf 'ready>'; exec /bin/cat"))
            return result["session_id"], result["initial_windows"][0]["block_ids"][0]

        others = [shell(f"other-{i}")[1] for i in range(11)]
        sid, bid = shell("saved")
        wid = json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]["window_id"]

        def owner(pane):
            return json.loads(lab("block", "call", "size", "-b", pane)).get("owner")

        def screen(pane):
            return lab("capture", "-b", pane, "--trim").strip()

        with desktop(local, False, last_window=(host, sid, wid)) as client:
            original = wait_for("saved window grid", lambda: owner(bid))
            local("-C", client, "do", "pane.send_key", "key=x")
            wait_for("input on the saved tab", lambda: screen(bid) == "ready>x")
            assert all(not owner(pane) and screen(pane) == "ready>" for pane in others)
            assert len(connections) == 2, "expected one control and one terminal connection"
            print("Packaged Saurus restored the saved remote tab and typed only in that pane.")
            # Cut only the test relay. The desktop must keep its own selection
            # even if the server's active window has changed in the meantime.
            link.close()
            (lab.home / "delayed.sock").unlink()
            lab("window", "new", "latest", "-s", sid, "--shell=none", "--", "/bin/sh", "-c",
                "stty raw -echo; printf 'latest>'; exec /bin/cat")
            view = json.loads(lab("session", "inspect", sid, "--json"))
            latest = next(w for w in view["windows"] if w["window_id"] == view["active_window_id"])
            assert latest["window_id"] != wid
            new_pane = latest["focused_block_id"]
            connections.clear()
            assert link.enter_context(delayed(lab, .120, connections=connections)) == address
            # One control, the saved display, then read-ahead for its sibling.
            wait_for("reconnected desktop", lambda: len(connections) >= 3 and owner(bid) == original)
            local("-C", client, "do", "pane.send_key", "key=y")
            wait_for("input after reconnect", lambda: screen(bid) == "ready>xy")
            assert not owner(new_pane) and screen(new_pane) == "latest>"
            assert all(not owner(pane) and screen(pane) == "ready>" for pane in others)
            assert len(connections) == 3, "unrelated or duplicate display after reconnect"
            print("Packaged Saurus recovered its own tab among 12 sessions after a simulated outage.")


def startup_probe(lab):
    # .zshrc can run after the first network resize. Record the dimensions
    # seen by the first user startup script instead, before printing a prompt.
    path = lab.home / "launch-sizes"
    setup = "stty raw -echo; printf 'lab>'; exec /bin/cat"
    (lab.home / ".zshenv").write_text('stty size >> "$ZDOTDIR/launch-sizes"\n' + setup + "\n")
    first = json.loads(lab("new", "work", "--json", "--shell=none", "--", "/bin/sh", "-c", setup))
    launches = 0

    def verify(action, size):
        nonlocal launches
        launches += 1
        wait_for("startup " + action, lambda: path.exists() and len(path.read_text().splitlines()) >= launches)
        lines = path.read_text().splitlines()
        assert len(lines) == launches, lines
        measured = list(map(int, lines[-1].split()))
        assert measured == [size["rows"], size["columns"]], (action, measured, size)
        assert size["cell_width_px"] > 0 and size["cell_height_px"] > 0, size
        return measured

    return first, verify


def panes(lab):
    return {block["block_id"]: session["session_id"]
            for session in json.loads(lab("ls", "--json"))["sessions"]
            for window in json.loads(lab("session", "inspect", session["session_id"], "--json"))["windows"]
            for layer in window["layers"] for block in layer["blocks"]}


def owned_grid(lab, bid):
    size = json.loads(lab("block", "call", "size", "-b", bid))
    if size.get("owner") and size.get("desired"):
        return size


def launch_sizes(server, reference=False):
    with endpoint(server) as lab, ExitStack() as stack:
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter))
        local = metered_profile(stack, lab, True, address)
        first, verify = startup_probe(lab)
        first_id = first["initial_windows"][0]["block_ids"][0]
        with desktop(local, reference, relay_pids=meter, fresh=reference, test_actions=reference) as client:
            wait_for("initial grid", lambda: owned_grid(lab, first_id))
            known = {first_id}
            grids = []
            for action in ("client.tab.new", "pane.split.right", "pane.split.down", "client.tab.new",
                           "session.new", "pane.split.left", "pane.new_floating"):
                lab("-C", client, "do", action)
                new = wait_for("create " + action, lambda: panes(lab).keys() - known)
                assert len(new) == 1, new
                bid = new.pop()
                known.add(bid)
                size = wait_for("ownership " + action, lambda: owned_grid(lab, bid))
                grids.append(verify(action, size))
            print("Rex" if reference else "Saurus", "launch grids on", Path(server).name, grids)


def packaged(server=REX):
    """Drive the actions behind the Mac shortcuts, using only disposable profiles."""
    with endpoint(SAURUS) as local, endpoint(server) as lab, delayed(lab, .120) as address:
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        first, verify = startup_probe(lab)
        sid = first["session_id"]
        first_id = first["initial_windows"][0]["block_ids"][0]
        local("api", "call", "hosts.put", json.dumps({"host": {"label": "Delay", "endpoints": [address]}}))

        def client_present():
            clients = json.loads(lab("client", "ls", "--json"))["clients"]
            return any(sid in (row.get("session_ids") or []) for row in clients)

        def capture(bid):
            # A login banner may wrap when the tab is split.
            text = lab("capture", "-b", bid, "--trim").strip()
            return text[text.index("lab>"):] if "lab>" in text else None

        with desktop(local, False) as client:
            def perform(action, **args):
                local("-C", client, "do", action, *[f"{k}={v}" for k, v in args.items()])

            wait_for("remote attachment", client_present)
            # Allow the attachment's first public snapshot to reach the Mac.
            time.sleep(.55)
            perform("session.select", session_id=sid)
            wait_for("selected remote session", lambda: owned_grid(lab, first_id))
            expected = {first_id: "lab>"}
            for action, key in (("client.tab.new", "k"), ("pane.split.right", "j"), ("session.new", "m")):
                perform(action)
                # Type during the simulated round trip, before the client can
                # know the new pane ID. The old shell must never see this key.
                perform("pane.send_key", key=key)
                new = wait_for("creation " + action, lambda: panes(lab).keys() - expected.keys())
                assert len(new) == 1, new
                bid = new.pop()
                verify(action, wait_for("ownership " + action, lambda: owned_grid(lab, bid)))
                assert {b: capture(b) for b in expected} == expected, action
                expected[bid] = "lab>" + key
                wait_for("early input " + action, lambda: capture(bid) == expected[bid])
                perform("pane.send_key", key="x")
                expected[bid] += "x"
                wait_for("input " + action, lambda: capture(bid) == expected[bid])
                locations = panes(lab)
                actual = {b: capture(b) for b in locations}
                assert actual == expected, (actual, expected)
                assert (locations[bid] == sid) == (action != "session.new")
            print("Packaged Saurus launched at the correct size and typed only in new panes on", Path(server).name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Also measure a previous desktop helper")
    parser.add_argument("--packaged", action="store_true", help="Also launch an isolated Mac app")
    parser.add_argument("--native", action="store_true", help="Also run the built Swift UI test on both servers")
    args = parser.parse_args()
    if args.baseline:
        check(args.baseline)
    check(SAURUS)
    for server in (REX, SAURUS):
        fullscreen(server)
    if args.packaged:
        packaged_restore()
        launch_sizes(REX, reference=True)
        for server in (REX, SAURUS):
            launch_sizes(server)
            packaged(server)
    if args.native:
        for server in (REX, SAURUS):
            native(server)
