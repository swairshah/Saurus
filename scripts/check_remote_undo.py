"""Close and restore a watched terminal before the other desktop sees the close."""

from base64 import b64decode
import json

from check_remote_latency import delayed
from check_rex_desktop import wait_for
from check_session_traffic import Meter
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(close, *, hidden=False):
    meter, connections = Meter(), []
    with endpoint(REX) as lab, delayed(lab, .120, meter=meter, connections=connections) as address:
        row = json.loads(lab("new", "undo", "--json", "--shell=none", "--", "/bin/sh", "-c",
                             "stty raw -echo; printf 'ready>'; exec /bin/cat"))
        sid = row["session_id"]
        window = row["initial_windows"][0]
        wid, bid = window["window_id"], window["block_ids"][0]
        if hidden:
            other = json.loads(lab("new", "visible", "--json", "--shell=none", "--", "/bin/cat"))
            current = other["initial_windows"][0]["block_ids"][0]
        cmd = [SAURUS, "-S", address, "--autostart=false"]
        local = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env) as (app, until), bridge(local, lab.env, raw=True) as (peer, _):
            app("saurus.subscribe", label="observer")
            until(lambda m: m["type"] == "state")
            peer_id = peer("session.attach", session_id=sid)["client_id"]
            grid = {"cols": 87, "rows": 31, "cell_width_px": 9, "cell_height_px": 18}
            app("saurus.watch", blocks=[bid], interactive=bid, sizes={bid: grid},
                visible_blocks=[bid], prefetch_session_id=sid)
            def snapshot():
                msg = until(lambda m: m["type"] == "replay" and m["block_id"] == bid)
                assert b"ready>" in b64decode(msg["data"])
            snapshot()

            def observer():
                return next(c for c in peer("client.list")["clients"]
                            if c.get("info", {}).get("label") == "observer")

            owner = observer()["client_id"]
            assert sid in observer()["session_ids"]
            if hidden:
                app("saurus.watch", blocks=[bid, current], visible_blocks=[current],
                    prefetch_session_id=other["session_id"], sizes={current: grid}, interactive=current)
                until(lambda m: m["type"] == "replay" and m["block_id"] == current)
                wait_for("single visible stream", lambda: len(meter.data()[0]) == 1)
                visible, count = meter.data()[0], len(connections)
            args = {"session.close_window": {"window_id": wid}, "session.destroy": {},
                    "block.close": {"block_id": bid}}[close]
            peer(close, session_id=sid, undoable_for_secs=20, **args)
            restored = peer("client.undo_close")
            assert (restored["session_id"], restored["block_id"]) == (sid, bid), restored
            peer("session.attach", session_id=sid)
            if close == "session.close_window":
                peer("session.own_block", session_id=sid, block_ids=[bid], mode="take")
            if not hidden:
                snapshot()
            # A layout request already on the wire can read the restored
            # label before the observer even receives the close event.
            wait_for("session attachment", lambda: sid in (observer().get("session_ids") or []))

            def restored_grid():
                size = json.loads(lab("block", "call", "size", "-b", bid))
                if any(item["client_id"] == owner for item in size.get("desired") or []):
                    return size

            size = wait_for("restored terminal grid", restored_grid)
            desired = next(item for item in size["desired"] if item["client_id"] == owner)
            assert (desired["columns"], desired["rows"]) == (87, 31), desired
            if close == "session.close_window":
                assert size["owner"] == peer_id, size
            elif close == "session.destroy":
                assert (size["cell_width_px"], size["cell_height_px"]) == (9, 18), size
            if hidden:
                peer("session.set_window_label", session_id=sid, window_id=wid, label="hidden")
                until(lambda m: m["type"] == "state" and any(
                    w.get("label") == "hidden" for s in m["state"]["sessions"] for w in s["windows"]))
                assert meter.data()[0] == visible and len(connections) == count
                app("saurus.watch", blocks=[bid, current], visible_blocks=[bid],
                    prefetch_session_id=sid, interactive=bid)
                snapshot()
            peer("session.set_window_label", session_id=sid, window_id=wid, label="after-undo")
            until(lambda m: m["type"] == "state" and any(
                w.get("label") == "after-undo" for s in m["state"]["sessions"] for w in s["windows"]))
            app("block.method", block_id=bid, method="write", args={"data": "k"})
            wait_for("echo in original shell",
                     lambda: lab("capture", "-b", bid, "--trim").strip().endswith("ready>k"))
            echo = until(lambda m: m["type"] == "output" and m["block_id"] == bid)
            assert b64decode(echo["data"]) == b"k", echo
            print(close, "hidden" if hidden else "visible", "restored the attachment, grid, live layout and echo.")


if __name__ == "__main__":
    for operation in ("session.destroy", "session.close_window", "block.close"):
        check(operation)
    check("session.destroy", hidden=True)
