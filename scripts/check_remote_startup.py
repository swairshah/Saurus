"""Measure a reconnect and a quick tab switch on a private, delayed Rex server."""

import argparse
from base64 import b64decode
import json
from pathlib import Path
import subprocess
import time

from check_remote_latency import delayed, many_sessions
from compare import REX, SAURUS, endpoint
from reverse import bridge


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
                send("saurus.subscribe", label="Mac", prepare_selected=True, preferred_session_id=sid,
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
    args = parser.parse_args()
    pair = (args.baseline, SAURUS) if args.baseline else (SAURUS,)
    many_sessions(pair * 3, restore=True)
    quick_switch(pair * 3)
