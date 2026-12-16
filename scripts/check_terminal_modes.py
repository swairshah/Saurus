"""Compare terminal modes with Rex using a live PTY and title barriers."""

import json
import os
import sys
import time
from pathlib import Path

from compare import REX, SAURUS, endpoint
from reverse import bridge

PROGRAM = r"""
import os, sys, tty, json
tty.setraw(0)
for i, seq in enumerate(json.loads(sys.argv[1])):
    os.write(1, seq.encode() + f"\x1b]2;step-{i}\x07".encode())
    while os.read(0, 1) != b"!":
        pass
"""
# Compare every row, including defaults and omission of false optional
# flags. Read after the server has parsed the title following each sequence.
STEPS = [
    "",
    "\x1b[4;20h\x1b[12l\x1b[?4;12;1000;1003;1004;1006;1016;2004h",
    "\x1b[?25;7;1007;2027l",
    "\x1b[?1049h",
    "\x1b[?1049l",
    "\x1b[?1015h\x1b[?1003l",
    "\x1bc",
    "\x1b[?47h",
    "\x1b[?47l",
    "\x1b[?1047h",
    "\x1b[?1047l",
    "\x1b[?1;3;4;5;6;8;9;12;40;45;66;67;69h",
    "\x1b[?1000;1002;1003;1004;1005;1006;1015;1016;1039;1045;1048h",
    "\x1b[?2004;2026;2031;2033;2048;5522;9001h",
    "\x1b[?7;25;1007;1035;1036;2027l\x1b[2;4;20h\x1b[12l",
    "\x1b[!p",
    "\x1bc",
    "\x1b=",
    "\x1b>",
    "\x1b[?1;25s\x1b[?1h\x1b[?25l",
    "\x1b[?1;25r",
    "\x1bc\x1b[?40h\x1b[?3h",
    "\x1b[?40l\x1b[?3l",
    "\x1b[1 q",
    "\x1b[2 q",
    "\x1b[5 q",
    "\x1b[0 q",
    "\x1b[?1049h\x1b[?1049s\x1b[?1049l",
    "\x1b[?1049r",
    "\x1bc",
    "\x1b[?1h\x1b[?25l\x1b[?1;25r",
    "\x1b[?1h\x1b[?25l\x1b[?1;25s\x1b[!p",
    "\x1b[?1;25r",
    "\x1bc\x1b[?1;25r",
]


def get_modes(server):
    with endpoint(server) as lab:
        created = json.loads(
            lab(
                "new",
                "modes",
                "--json",
                "--shell=none",
                "--",
                sys.executable,
                "-c",
                PROGRAM,
                json.dumps(STEPS),
            )
        )
        sid = created["session_id"]
        bid = created["initial_windows"][0]["block_ids"][0]
        pane = dict(session_id=sid, block_id=bid)
        with bridge(
            [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
        ) as (send, _):
            send("session.attach", session_id=sid)

            def method(name, **args):
                return send("block.method", **pane, method=name, args=args)

            states = []
            for i, seq in enumerate(STEPS):
                for _ in range(250):
                    if method("title").get("title") == f"step-{i}":
                        break
                    time.sleep(0.01)
                else:
                    raise AssertionError((server, i, seq))
                states.append(method("modes"))
                if i + 1 < len(STEPS):
                    method("write", data="!")
            return states


def compare():
    reference = get_modes(REX)
    assert len(reference[0]["modes"]) == 44
    servers = [SAURUS]
    if portable := os.environ.get("SAURUS_PORTABLE"):
        servers.append(portable)
    for server in servers:
        for i, (actual, expected) in enumerate(
            zip(get_modes(server), reference, strict=True)
        ):
            assert actual["screen"] == expected["screen"], (
                server,
                i,
                STEPS[i],
                actual["screen"],
            )
            rows = actual["modes"]
            assert len(rows) == len(expected["modes"]), (server, i, len(rows))
            for got, want in zip(rows, expected["modes"]):
                assert got == want, (server, i, STEPS[i], got, want)
        print(
            f"{Path(server).name} matched all 44 Rex terminal modes in {len(reference)} states."
        )


if __name__ == "__main__":
    compare()
