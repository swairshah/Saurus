"""Select a newly created Rex session or tab before a delayed Mac receives its layout."""
from contextlib import ExitStack
import json
import sys
import threading
import time
import uuid

from check_cold_input import RECORDER, check_log, job
from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import endpoint, REX, SAURUS
from reverse import bridge


def check(primary):
    gate = threading.Event()
    gate.set()
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter, reply_gate=gate))
        local = metered_profile(stack, lab, primary, address)
        old, first, previous = job(lab, "Existing")
        client = stack.enter_context(desktop(local, False, relay_pids=meter))
        control = lab.address if primary else local.address
        send, _ = stack.enter_context(bridge([SAURUS, "-S", control, "--autostart=false"],
                                             local.env, raw=True))

        def action(name, timeout=7500, **args):
            return send.start("client.perform", client_id=client, action=name,
                              args=args, timeout_ms=timeout)

        def attached(sid):
            return any(sid in (r.get("session_ids") or [])
                       for r in json.loads(lab("client", "ls", "--json"))["clients"])

        def measured(bid):
            size = json.loads(lab("block", "call", "size", "-b", bid))
            if any(row["client_id"] == size.get("owner") for row in size.get("desired") or []):
                return size["columns"], size["rows"]

        def verify(path, text, bid):
            wait_for("missing key on " + path.name, lambda: path.exists() and
                     len(path.read_bytes().splitlines()) >= len(text))
            check_log(path, text, wait_for("pane measurement", lambda: measured(bid)))

        wait_for("desktop actions", lambda: json.loads(local("-C", client, "actions", "--json"))["actions"])
        wait_for("remote attachment", lambda: attached(old))
        send.finish(action("session.select", session_id=old))
        wait_for("first pane", lambda: measured(first))
        for tab in (False, True):
            if not primary:
                gate.clear()
            try:
                if tab:
                    path = lab.home / "Tab"
                    reply = json.loads(lab("window", "new", "Tab", "-s", sid, "--json", "--shell=none",
                                           "--", sys.executable, "-I", "-u", "-c", RECORDER, str(path), "primary"))
                    bid = reply["block_ids"][0]
                    target = dict(session_id=sid, window_id=reply["window_id"])
                else:
                    sid, bid, path = job(lab, "Immediate")
                    target = dict(session_id=sid)
                start = time.monotonic()
                selection = action("session.select", **target)
                if not primary:
                    # The Saurus server dispatches in request order. Stall the
                    # independent host until both actions are in the queue.
                    key = action("pane.send_key", key="a")
                    time.sleep(.35)
                    check_log(previous, "" if not tab else "a")
            finally:
                gate.set()
            send.finish(selection)
            elapsed = round(1000 * (time.monotonic() - start))
            if primary:
                # Rex can dispatch concurrent calls in either order.
                key = action("pane.send_key", key="a")
            send.finish(key)
            verify(path, "a", bid)
            check_log(previous, "" if not tab else "a")
            previous = path
            print("primary" if primary else "saved", path.name, elapsed, "ms to select", flush=True)

        # A truly stale window may fall back to the selected tab.
        send.finish(action("session.select", session_id=sid, window_id="window:" + str(uuid.uuid4())))
        send.finish(action("pane.send_key", key="b"))
        verify(path, "ab", bid)
        if primary:
            missing = action("session.select", session_id="session:" + str(uuid.uuid4()))
            error = send.finish(missing, error="internal")
            assert "unavailable" in error["message"], error
        else:
            gate.clear()
            try:
                late, _, lost = job(lab, "Expired")
                send.finish(action("session.select", timeout=100, session_id=late), error="timeout")
            finally:
                gate.set()
            wait_for("late layout", lambda: attached(late))
            time.sleep(.65)
            send.finish(action("pane.send_key", key="c"))
            verify(path, "abc", bid)
            check_log(lost, "")


if __name__ == "__main__":
    check(False)
    check(True)
