"""Measure a reconnect and a quick tab switch on a private, delayed Rex server."""

import argparse
from base64 import b64decode
import json
from pathlib import Path
import subprocess
import time

from check_remote_latency import delayed, many_sessions
from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint
from reverse import bridge


def relaunch():
    """Measure the packaged app's first measured grid, including the remote handshake."""
    connections = []
    with endpoint(SAURUS) as local, endpoint(REX) as lab, delayed(lab, .120, connections=connections) as address:
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        spec = json.dumps({"host": {"label": "Delayed", "endpoints": [address]}})
        host = json.loads(local("api", "call", "hosts.put", spec))["host"]["id"]

        def create(name):
            row = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/sh", "-c",
                                 "stty raw -echo; printf 'ready>'; exec /bin/cat"))
            win = row["initial_windows"][0]
            return row["session_id"], win["window_id"], win["block_ids"][0]

        sessions = [create(f"project-{i:02}") for i in range(24)]
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (probe, _):
            for sid, _, _ in sessions:
                probe("session.attach", session_id=sid)

            def measure(i, target):
                sid, wid, bid = target
                connections.clear()
                with desktop(local, False, last_window=(host, sid, wid), reuse=i > 0) as client:
                    deadline = time.monotonic() + 8
                    while time.monotonic() < deadline:
                        grid = probe("block.method", session_id=sid, block_id=bid, method="size", args={})
                        if grid.get("owner") and grid.get("cell_width_px") and grid.get("cell_height_px"):
                            break
                        time.sleep(.005)
                    else:
                        raise TimeoutError("missing grid on saved tab")
                    elapsed = round((time.monotonic() - connections[0]) * 1000)
                    key = str(i)
                    local("-C", client, "do", "pane.send_key", "key=" + key)
                    wait_for("input in saved tab",
                             lambda: lab("capture", "-b", bid, "--trim").strip() == "ready>" + key)
                    current = {s["session_id"] for s in json.loads(lab("ls", "--json"))["sessions"]}
                    clients = json.loads(lab("client", "ls", "--json"))["clients"]
                    owner = next(c for c in clients if c["client_id"] == grid["owner"])
                    assert set(owner["session_ids"]) == current, "stale remote session list after relaunch"
                    assert len(connections) == 2, "expected one control and one selected display"
                    print(f"Saved tab, launch {i+1}: {elapsed} ms to measured PTY, correct key {key}", flush=True)

            # Each launch uses the same Mac profile but an untouched terminal.
            for i in range(4):
                measure(i, sessions[-i-1])
            lab("kill", sessions[0][0])
            lab("session", "rename", sessions[1][0], "renamed")
            added = create("new-while-offline")
            probe("session.attach", session_id=added[0])
            measure(4, added)
            measure(5, sessions[1])


def quick_switch(helpers):
    connections = []
    with endpoint(REX) as lab, delayed(lab, .12, connections=connections) as address:
        for helper in set(helpers):
            subprocess.run([helper, "--version"], env=lab.env, check=True, capture_output=True, timeout=10)
        for i in range(4):
            args = ("new", "tabs") if i == 0 else ("window", "new", f"tab{i}", "-s", "tabs")
            lab(*args, "--shell=none", "--", "/bin/sh", "-c",
                'stty raw -echo; printf "%s" "$1"; exec /bin/cat', "pane", f"tab-{i}>")
        view = json.loads(lab("session", "inspect", "tabs", "--json"))
        sid = view["session_id"]
        windows = view["windows"]
        first, target = (windows[k]["focused_block_id"] for k in (-1, 0))
        grid = dict(cols=90, rows=33, cell_width_px=10, cell_height_px=20)
        for n, helper in enumerate(helpers):
            connections.clear()
            with bridge([helper, "-S", address, "--autostart=false"], lab.env) as (send, until):
                send("saurus.subscribe", label="Mac", prepare_selected=True, layout_first=True, preferred_session_id=sid,
                     startup_window_id=windows[-1]["window_id"])
                until(lambda m: m["type"] == "state")
                assert len(connections) == 2, "opened unselected panes before layout"
                mounted = time.monotonic()
                mount = send.start("saurus.watch", blocks=[first], interactive=first,
                                   prefetch_session_id=sid, sizes={first: grid})
                screen = until(lambda m: m["type"] == "replay" and m["block_id"] == first)
                assert b"tab-3>" in b64decode(screen["data"])
                send.finish(mount)
                time.sleep(max(0, mounted + .300 - time.monotonic()))
                start = time.monotonic()
                send.start("saurus.prepare_tab", block_id=target)
                watch = send.start("saurus.watch", blocks=[first, target], visible_blocks=[target],
                                   interactive=target, prefetch_session_id=sid, sizes={target: grid})
                screen = until(lambda m: m["type"] == "replay" and m["block_id"] == target)
                frame = time.monotonic() - start
                assert b64decode(screen["data"]).count(b"tab-0>") == 1
                key = str(n % 10)
                write = send.start("block.method", block_id=target, method="write", args={"data": key})
                out = until(lambda m: m["type"] == "output" and m["block_id"] == target)
                echo = time.monotonic() - start
                assert b64decode(out["data"]) == key.encode()
                assert send.finish(write)["bytes_written"] == 1
                send.finish(watch)
                opens = [round((t - mounted) * 1000) for t in connections[2:]]
                print(f"{Path(helper).name} switch after {1000*(start-mounted):.0f} ms | "
                      f"replay {1000*frame:.1f} ms | echo {1000*echo:.1f} ms | sibling opens (ms) {opens}",
                      flush=True)
                if helper == SAURUS:
                    assert len(opens) == 3, "expected one display connection for each sibling"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Path to a previous Saurus helper")
    parser.add_argument("--packaged", action="store_true", help="Relaunch the Mac app with a saved remote tab")
    parser.add_argument("--large", action="store_true", help="Also connect to 48 sessions without saved IDs")
    args = parser.parse_args()
    pair = (args.baseline, SAURUS) if args.baseline else (SAURUS,)
    many_sessions(pair * 3, restore=True)
    quick_switch(pair * 3)
    if args.large:
        many_sessions(pair * 3, count=48)
    if args.packaged:
        relaunch()
