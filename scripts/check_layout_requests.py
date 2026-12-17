"""Check public layout errors and prove rejected layouts leave no commands running."""
import json
from pathlib import Path
import time

from compare import endpoint, REX, SAURUS
from reverse import bridge

SHELL = "com.superlogical.terminal.shell"
OPTIONS = dict(shell="none", command=["/bin/cat"])
BLOCK = dict(flavor=SHELL, options=OPTIONS)
LEAF = dict(block=BLOCK)
SPLIT = dict(direction="vertical", ratio=.5, before=LEAF, after=LEAF)


def marker_leaf(path):
    command = ["/bin/sh", "-c", 'printf ran > "$1"; exec /bin/cat', "check", str(path)]
    return dict(block=dict(BLOCK, options=dict(OPTIONS, command=command)))


def check(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True,
    ) as (send, _):
        info = json.loads(lab("new", "lab", "--json", "--shell=none", "--", "/bin/cat"))
        sid = info["session_id"]
        bid = info["initial_windows"][0]["block_ids"][0]
        send("session.attach", session_id=sid)

        def inventory():
            sessions = send("session.list")["sessions"]
            windows = send("session.view", session_id=sid)["windows"]
            blocks = send("session.list_blocks", session_id=sid)["blocks"]
            return ([s["session_id"] for s in sessions], [w["window_id"] for w in windows],
                    [b["block_id"] for b in blocks])

        def reject(method, reason, code="bad_request", **params):
            error = send.finish(send.start(method, **params), error=code)
            assert reason in error["message"], (method, params, error)

        initial = inventory()
        rejected = lab.home / "rejected"
        probe = marker_leaf(rejected)
        bad_child = dict(split=dict(SPLIT, before=probe, after=dict(block={})))
        for layout, reason in [
            (None, "layout is required"),
            ({}, "exactly one of block or split"),
            (dict(block={}), "flavor is required"),
            (dict(block=dict(options=OPTIONS)), "flavor is required"),
            (dict(block=dict(BLOCK, flavor="hello")), "invalid block flavor"),
            (dict(block=dict(flavor="x..y")), "invalid block flavor"),
            (dict(split=SPLIT, block=BLOCK), "exactly one of block or split"),
            (dict(split={}), "before child is required"),
            (dict(split=dict(SPLIT, direction="x")), "unknown split direction"),
            (dict(split=dict(SPLIT, ratio=1)), "split ratio must"),
            (dict(split=dict(SPLIT, ratio=-1)), "split ratio must"),
            (dict(split=dict(SPLIT, before={})), "layout split before: layout must"),
            (bad_child, "layout split after: invalid block flavor"),
            (dict(split=dict(before=probe, direction="horizontal")), "after child is required"),
            (dict(block=dict(BLOCK, label="test\nlabel")), "label contains control character"),
            (dict(block=dict(BLOCK, options=dict(OPTIONS, size=dict(columns=-1, rows=24)))),
             "ShellOptions.size.columns"),
            (dict(block=dict(BLOCK, options=123)), "decoding flavor options"),
        ]:
            reject("session.new_window", reason, session_id=sid, layout=layout)
        for flavor in ("com.xyz.world.shell", "com.superlogical.terminal.xxx"):
            reject("session.new_window", "block flavor not found", "not_found",
                   session_id=sid, layout=dict(block=dict(BLOCK, flavor=flavor)))
        for params, reason in [
            ({}, '["direction" "side"]'),
            (dict(side="after"), '["direction"]'),
            (dict(side="before", direction="right"), "unknown split direction"),
            (dict(side="top", direction="horizontal"), "unknown side"),
            (dict(side="before", direction="horizontal", ratio=1.2), "split ratio must"),
        ]:
            reject("session.new_split", reason, session_id=sid, anchor_id=bid, layout=LEAF, **params)
        reject("session.new_block", '["flavor"]', session_id=sid, options=OPTIONS)
        reject("session.create", "initial_windows[1]: layout split after: invalid block flavor",
               initial_windows=[dict(layout=probe), dict(layout=bad_child)])
        assert inventory() == initial

        # Zero and omitted ratios are defaults. A split inside a window may omit direction.
        for split in [dict(before=LEAF, after=LEAF), dict(before=LEAF, after=LEAF, direction="horizontal"),
                      dict(SPLIT, ratio=0)]:
            send("session.new_window", session_id=sid, layout=dict(split=split))
        accepted = lab.home / "accepted"
        send("session.new_split", session_id=sid, anchor_id=bid, direction="horizontal",
             side="after", layout=marker_leaf(accepted))
        deadline = time.monotonic() + 4
        while not accepted.exists() and time.monotonic() < deadline:
            time.sleep(.02)
        assert accepted.read_text() == "ran" and not rejected.exists()
        print(f"{Path(server).name} passed 26 invalid and 4 valid requests, including command markers.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
