"""Switch a full-screen terminal between two desktops over a delayed link."""

import argparse
from base64 import b64decode
from contextlib import ExitStack
import json
from statistics import median
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(width, *, rtt=.12):
    connections, meter = [], Meter()
    with endpoint(REX) as lab, delayed(lab, rtt, connections=connections, meter=meter) as address:
        row = json.loads(lab("new", "grid", "--json", "--shell=none", "--", "/bin/sh", "-c",
                             r"""stty raw -echo; printf '\033cprimary>\033[?1049h\033[?1003h\033[?1006h\033[Hstate-A'; exec /bin/cat"""))
        bid = row["initial_windows"][0]["block_ids"][0]
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (a, read_a), \
             bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (b, read_b):
            def grid():
                return a("block.method", block_id=bid, method="size", args={})

            for index, (send, read, cols) in enumerate(((a, read_a, 143), (b, read_b, width))):
                send("saurus.subscribe", label=f"viewer {index}")
                args = dict(cols=cols, rows=32, cell_width_px=9, cell_height_px=18)
                send("block.method", block_id=bid, method="resize", args=args)
                send("saurus.watch", blocks=[bid])
                replay = b64decode(read(lambda m: m["type"] == "replay")["data"])
                assert b"primary>" in replay and b"state-A" in replay
            b("saurus.state")
            initial = grid()
            first = initial["owner"]
            second, = [r["client_id"] for r in initial["desired"] if r["client_id"] != first]
            opened, original = len(connections), meter.data()[0]
            assert len(original) == 1
            timings = []
            history = b"state-A"
            for turn in range(4):
                a("saurus.watch", blocks=[bid], interactive=bid)
                assert grid()["owner"] == first
                start = time.monotonic()
                b("saurus.watch", blocks=[bid], interactive=bid)
                timings.append(round(1000 * (time.monotonic() - start)))
                state = grid()
                assert (state["owner"], state["columns"], state["rows"]) == (second, width, 32), state
                # The first byte after activation must follow any corrected
                # screen exactly once, without accidentally entering scrollback.
                token = f"#{turn}"
                b("block.method", block_id=bid, method="write", args={"data": token})
                output, replays = b"", []
                while token.encode() not in output:
                    msg = read_b(lambda m: m["type"] in ("output", "replay"))
                    data = b64decode(msg["data"])
                    if msg["type"] == "replay":
                        replays.append(data)
                    else:
                        output += data
                assert len(connections) == opened and meter.data()[0] == original, (
                    width, turn, "replaced the display connection")
                assert output == token.encode(), output
                if width == 143:
                    assert not replays, "redrew an unchanged grid"
                else:
                    assert len(replays) == 1 and history in replays[0] and b"primary>" in replays[0], (
                        width, turn, len(replays))
                history += output
            print(f"143 → {width} columns, {round(rtt*1000)} ms RTT, handoffs {timings} ms, "
                  f"median {median(timings)} ms, one display connection.")


def packaged(reference, rtt=.06):
    """Switch tabs by client action in a private, non-key Mac window."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter, connections = Meter(), []
        address = stack.enter_context(delayed(lab, rtt, connections=connections, meter=meter))
        local = metered_profile(stack, lab, reference, address)
        info = json.loads(lab("new", "Grid", "--json", "--shell=none", "--", "/bin/sh", "-c",
                              r"""stty raw -echo; printf '\033cprimary>\033[?1049h\033[Hstate-A'; exec /bin/cat"""))
        sid = info["session_id"]
        lab("window", "new", "other", "-s", sid, "--shell=none", "--", "/bin/cat")
        windows = json.loads(lab("session", "inspect", sid, "--json"))["windows"]
        first, second = windows
        bid = first["focused_block_id"]
        client = stack.enter_context(desktop(
            local, reference, relay_pids=meter, fresh=reference, test_actions=reference))

        def select(window):
            local("-C", client, "do", "session.select", "session_id=" + sid,
                  "window_id=" + window["window_id"])

        def grid(block=bid):
            return json.loads(lab("block", "call", "size", "-b", block))

        wait_for("attachment", lambda: any(sid in (r.get("session_ids") or [])
                                          for r in json.loads(lab("client", "ls", "--json"))["clients"]))
        # Let the initial session tree and the action registry reach AppKit.
        time.sleep(.8)
        select(first)
        owner = wait_for("first tab", lambda: grid().get("owner"))
        wait_for("measured grid", lambda: any(x["client_id"] == owner for x in grid().get("desired") or []))
        time.sleep(.5)
        initial = grid()
        fields = ("columns", "rows", "cell_width_px", "cell_height_px")
        raw, _ = stack.enter_context(bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True))
        other = raw("session.attach", session_id=sid)["client_id"]
        times, traffic = [], []
        for extra in (0, 0, 11, 11, 0):
            select(second)
            wait_for("second tab", lambda: grid(second["focused_block_id"]).get("owner") == owner)
            time.sleep(.4)
            args = {k: initial[k] for k in fields}
            args["columns"] += extra
            raw("block.method", session_id=sid, block_id=bid, method="resize", args=args)
            raw("session.own_block", session_id=sid, block_ids=[bid], mode="take")
            time.sleep(.3)
            assert grid()["owner"] == other, "a background tab took control"
            opened = len(connections)
            before, start_bytes = meter.data()
            assert len(before) == 2
            start = time.monotonic()
            select(first)
            wait_for("full-screen ownership", lambda: grid().get("owner") == owner)
            times.append(round(1000 * (time.monotonic() - start)))
            time.sleep(.3)
            state = grid()
            assert all(state[k] == initial[k] for k in fields), state
            after, end_bytes = meter.data()
            assert opened == len(connections) and before == after, "replaced a live display"
            traffic.append(end_bytes - start_bytes)
            if extra == 0:
                assert traffic[-1] == 0, traffic
        print(f"{'Rex' if reference else 'Saurus'}.app, {round(rtt*1000)} ms RTT, selection to ownership "
              f"{times} ms, data bytes {traffic}, original sockets retained.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--desktop", action="store_true", help="also exercise both private Mac apps")
    args = parser.parse_args()
    for width in (143, 127):
        check(width)
    if args.desktop:
        for reference in (True, False):
            packaged(reference)
