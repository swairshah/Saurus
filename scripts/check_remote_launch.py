"""Measure the desktop bridge opening shells on a private, delayed Rex server."""

import argparse
from base64 import b64decode
import json
from pathlib import Path
from statistics import median
import time

from check_remote_latency import delayed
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Also measure a previous desktop helper")
    args = parser.parse_args()
    if args.baseline:
        check(args.baseline)
    check(SAURUS)
