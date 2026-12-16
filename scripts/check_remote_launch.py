"""Measure the desktop bridge opening shells on a private, delayed Rex server."""

import argparse
from base64 import b64decode
import json
from pathlib import Path
from statistics import median
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint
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


def packaged():
    """Drive the actions behind the Mac shortcuts, using only disposable profiles."""
    with endpoint(SAURUS) as local, endpoint(REX) as lab, delayed(lab, .120) as address:
        # Only the test server reads this startup file. Replace the shell with
        # cat so a stray key in any pane can be detected without executing it.
        setup = "stty raw -echo; printf 'lab>'; exec /bin/cat"
        (lab.home / ".zshrc").write_text(setup + "\n")
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        first = json.loads(lab("new", "work", "--json", "--shell=none", "--", "/bin/sh", "-c", setup))
        sid = first["session_id"]
        first_id = first["initial_windows"][0]["block_ids"][0]
        local("api", "call", "hosts.put", json.dumps({"host": {"label": "Delay", "endpoints": [address]}}))

        def client_present():
            clients = json.loads(lab("client", "ls", "--json"))["clients"]
            return any(sid in (row.get("session_ids") or []) for row in clients)

        def panes():
            return {block["block_id"]: session["session_id"]
                    for session in json.loads(lab("ls", "--json"))["sessions"]
                    for window in json.loads(lab("session", "inspect", session["session_id"], "--json"))["windows"]
                    for layer in window["layers"] for block in layer["blocks"]}

        def grid(bid):
            size = json.loads(lab("block", "call", "size", "-b", bid))
            if size["owner"] and size["desired"]:
                assert size["cell_width_px"] > 0 and size["cell_height_px"] > 0, size
                return size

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
            wait_for("selected remote session", lambda: grid(first_id))
            expected = {first_id: "lab>"}
            for action, key in (("client.tab.new", "k"), ("pane.split.right", "j"), ("session.new", "m")):
                perform(action)
                # Type during the simulated round trip, before the client can
                # know the new pane ID. The old shell must never see this key.
                perform("pane.send_key", key=key)
                new = wait_for("creation " + action, lambda: set(panes()) - expected.keys())
                assert len(new) == 1, new
                bid = new.pop()
                wait_for("ownership " + action, lambda: grid(bid))
                assert {b: capture(b) for b in expected} == expected, action
                expected[bid] = "lab>" + key
                wait_for("early input " + action, lambda: capture(bid) == expected[bid])
                perform("pane.send_key", key="x")
                expected[bid] += "x"
                wait_for("input " + action, lambda: capture(bid) == expected[bid])
                locations = panes()
                actual = {b: capture(b) for b in locations}
                assert actual == expected, (actual, expected)
                assert (locations[bid] == sid) == (action != "session.new")
            print("Packaged Saurus opened and typed in each new Rex pane. Existing panes stayed unchanged.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Also measure a previous desktop helper")
    parser.add_argument("--packaged", action="store_true", help="Also launch an isolated Mac app")
    args = parser.parse_args()
    if args.baseline:
        check(args.baseline)
    check(SAURUS)
    if args.packaged:
        packaged()
