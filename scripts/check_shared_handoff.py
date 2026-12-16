"""Switch a full-screen terminal between two desktops over a delayed link."""

from base64 import b64decode
import json
from statistics import median
import time

from check_remote_latency import delayed
from check_session_traffic import Meter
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


if __name__ == "__main__":
    for width in (143, 127):
        check(width)
