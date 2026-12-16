#!/usr/bin/env python3
"""Check delivered PTY bytes from Rex and Saurus, including control sequences."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

from compare import endpoint, REX, SAURUS
from reverse import bridge

# Nothing typed in this fixture runs in a shell. The child captures raw bytes
# and sends one terminal-mode sequence before signalling readiness.
COLLECT = r"""
import os, sys, tty
tty.setraw(0)
if sys.argv[2] == "kitty":
    os.write(1, b"\x1b[>31u")
if sys.argv[2] == "bracketed":
    os.write(1, b"\x1b[?2004h\x1b[?1h")
if sys.argv[2] in ("normal", "drag", "motion", "pixels"):
    mode = {"normal": b"1000", "drag": b"1002"}.get(sys.argv[2], b"1003")
    fmt = b"1016" if sys.argv[2] == "pixels" else b"1006"
    os.write(1, b"\x1b[?2004h\x1b[?" + mode + b"h\x1b[?" + fmt + b"h\x1b[?1004h")
with open(sys.argv[1], "ab", buffering=0) as out:
    while True:
        data = os.read(0, 4096)
        if not data:
            break
        out.write(data)
"""


def exercise(exe, server):
    with endpoint(server) as test:

        def run(*args, bad=False):
            p = subprocess.run(
                [exe, "-S", test.address, "--autostart=false", *args],
                cwd=test.home,
                env=test.env,
                capture_output=True,
                timeout=8,
            )
            assert bool(p.returncode) == bad, (args[:4], p.stderr[:200])
            return p.stdout

        for mode in ["plain", "bracketed"]:
            out = test.home / mode
            session = json.loads(
                run(
                    "new",
                    mode,
                    "--json",
                    "--shell=none",
                    "--",
                    sys.executable,
                    "-c",
                    COLLECT,
                    str(out),
                    mode,
                )
            )
            key = session["initial_windows"][0]["block_ids"][0]
            for _ in range(300):
                if out.exists():
                    break
                time.sleep(0.01)
            assert out.exists()
            expected = bytearray()

            def check(data):
                expected.extend(data)
                for _ in range(150):
                    if out.stat().st_size >= len(expected):
                        break
                    time.sleep(0.01)
                assert out.read_bytes() == expected, (
                    mode,
                    out.read_bytes()[-80:],
                    expected[-80:],
                )

            def pasted(data):
                if mode == "bracketed":
                    return b"\x1b[200~" + data + b"\x1b[201~"
                return data.replace(b"\n", b"\r")

            time.sleep(0.05)
            run("send", "-b", key, "--submit", "one\ntwo\n")
            check(pasted(b"one\ntwo") + b"\r")
            run(
                "send-key",
                "-b",
                key,
                "up",
                "ctrl+up",
                "shift+enter",
                "alt+x",
                "F1",
                "ctrl+c",
            )
            check(
                (b"\x1bOA" if mode == "bracketed" else b"\x1b[A")
                + b"\x1b[1;5A\x1b[27;2;13~\x1bx\x1bOP\x03"
            )
            call = ("block", "call", "-b", key, "input")
            parts = [
                {"text": "\x1bRAW"},
                {"paste": "α\nβ\x03\t\x1b\x7f\u0000"},
                {"key": "enter"},
            ]
            result = json.loads(run(*call, json.dumps({"parts": parts})))
            payload = b"\x1bRAW" + pasted("α\nβ \t   ".encode()) + b"\r"
            assert result["bytes_written"] == len(payload)
            check(payload)
            for wrong in [{"key": "unknown-thing"}, {"text": "x", "paste": "y"}, {}]:
                run(
                    *call,
                    json.dumps({"parts": [{"text": "should not leak"}, wrong]}),
                    bad=True,
                )
            run("send", "-b", key, "done")
            check(b"done")
        print(
            Path(exe).name,
            "→",
            Path(server).name,
            "plain and bracketed input, modified keys and rejected batches passed.",
        )


def forwarded_keys(server):
    """Record individual wire events with the PTY in legacy and CSI-u mode."""
    events = [
        ("key_b", "", "b", 98),
        ("key_b", "", "", 98),
        ("key_b", "ctrl", "", 98),
        ("key_b", "ctrl+caps_lock", "", 98),
        ("key_b", "alt", "∫", 98, "alt"),
        ("key_b", "alt", "b", 98),
        ("key_b", "shift", "B", 98, "shift"),
        ("digit_5", "shift", "%", 53, "shift"),
        ("key_y", "ctrl", "", 120),
        ("arrow_up", "shift", "", 0),
        ("arrow_up", "", "", 0, "", "repeat"),
        ("arrow_up", "", "", 0, "", "release"),
        ("key_a", "", "a", 97, "", "release"),
        ("enter", "", "", 0),
        ("key_c", "super", "", 99),
        ("key_a", "caps_lock", "A", 97),
        ("key_a", "", "a", 97, "", "press", True),
        ("numpad_enter", "", "", 0),
        ("key_c", "ctrl", "", 0),
        ("key_a", "", "", 0),
        ("key_z", "super", "z", 122),
        ("space", "", " ", 32),
        ("key_b", "alt", "b", 98, "alt"),
        ("key_b", "alt", "", 98, "alt"),
        ("key_b", "alt", "∫", 98, ""),
        ("key_b", "alt+shift", "ı", 98, "alt+shift"),
        ("key_b", "alt+shift", "ı", 98, "shift"),
        ("key_y", "alt", "x", 120, "alt"),
        ("key_e", "alt", "", 101, "alt", "press", True),
        ("arrow_up", "alt", "", 0, "alt"),
        ("key_b", "shift+alt", "B", 98, "shift"),
        ("key_a", "alt", "å", 97, "alt", "release"),
        *(("key_x", "", "x", 120, "", action) for action in (0, 1, 2, "0", "1", "2", 3, "down")),
    ]
    recorded = []
    with endpoint(server) as lab:
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        for mode in ("plain", "kitty"):
            out = lab.home / mode
            lab(
                "new",
                mode,
                "--shell=none",
                "--",
                sys.executable,
                "-c",
                COLLECT,
                str(out),
                mode,
            )
            sid = next(
                s["session_id"]
                for s in json.loads(lab("ls", "--json"))["sessions"]
                if s.get("label") == mode
            )
            for _ in range(200):
                if out.exists():
                    break
                time.sleep(0.01)
            assert out.exists()
            time.sleep(0.05)
            with bridge(cli, lab.env, raw=True) as (send, _):
                send("session.attach", session_id=sid)
                for args in events:
                    key, mods, text, base = args[:4]
                    payload = dict(
                        key=key,
                        mods=mods,
                        text=text,
                        unshifted_codepoint=base,
                        consumed_mods=args[4] if len(args) > 4 else "",
                        action=args[5] if len(args) > 5 else "press",
                        composing=len(args) > 6,
                    )
                    result = send("client.key", session_id=sid, key=payload)
                    assert result["handled"] is False, (args, result)
                    # Escape and F2 are not otherwise present as a pair. A
                    # per-event boundary catches extra output even for key-up.
                    for name in ("escape", "f2"):
                        send(
                            "client.key",
                            session_id=sid,
                            key=dict(key=name, action="press"),
                        )
                marker = b"\x1b\x1bOQ" if mode == "plain" else b"\x1b[27u\x1b[1;1:1Q"
                for _ in range(160):
                    data = out.read_bytes()
                    if data.count(marker) >= len(events):
                        break
                    time.sleep(0.01)
                rows = data.split(marker)
                assert len(rows) == len(events) + 1 and not rows[-1], (
                    mode,
                    data[:100],
                    data[-60:],
                )
                recorded.extend(zip([mode] * len(events), events, rows[:-1]))
    return recorded


def input_actions(server):
    """Exercise the same raw key through the shortcut and direct terminal APIs."""
    with endpoint(server) as lab:
        out = lab.home / "keys"
        created = json.loads(lab("new", "keys", "--json", "--shell=none", "--",
                                 sys.executable, "-c", COLLECT, str(out), "normal"))
        sid = created["session_id"]
        pane = dict(session_id=sid, block_id=created["initial_windows"][0]["block_ids"][0])
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)
            for _ in range(250):
                modes = send("block.method", **pane, method="modes", args={})["modes"]
                if out.exists() and any(m["number"] == 1004 and m["set"] for m in modes):
                    break
                time.sleep(.01)
            else:
                raise AssertionError("missing raw terminal")

            def event(kind, payload):
                return send.start("block.event", **pane, event=dict(type=kind, payload=payload))

            for payload in ({"action": 1}, {"action": "1"}, {}, {"action": "out"}, {"action": "0"}):
                send.finish(event("focus", payload))
            actions = [0, 1, 2, "0", "1", "2", "unknown", 3, -1]
            for action in actions:
                send.finish(event("key", dict(key="key_y", text="y", action=action)))
            assert not send("client.key", **pane, key={"text": "z"})["handled"]
            send("client.set_script", scripts=[dict(name="actions", source="""
                local n = 0
                rex.bind("x", function(ctx, ev)
                    n = n + 1
                    local expected = n % 2 == 1 and "press" or "repeat"
                    assert(ev.action == expected and ev.payload.action == expected)
                    return true
                end)
            """)])
            for action in actions:
                key = dict(key="key_x", text="x", action=action)
                assert send("client.key", **pane, key=key)["handled"] == (action in (0, 2, "0", "2"))
            assert send("client.key", **pane, key=dict(text="x", unshifted_codepoint=120))["handled"]
            for bad in [None, False, [], {"action": "press"}, .25, "1.5"]:
                key = dict(key="key_x", text="x", action=bad)
                send.finish(send.start("client.key", **pane, key=key), "bad_request")
                for kind in ("focus", "key", "mouse"):
                    send.finish(event(kind, key), "bad_request")
            for kind in ("key", "focus", "paste", "mouse", "wheel"):
                send.finish(event(kind, []), "bad_request")
            for invalid in [dict(text=1), dict(key=5), dict(mods=[]), dict(composing=1),
                            dict(consumed_mods=False), dict(unshifted_codepoint=2**31)]:
                send.finish(event("key", invalid), "bad_request")
                send.finish(send.start("client.key", **pane, key=invalid), "bad_request")
            send.finish(event("paste", dict(text=True)), "bad_request")
            send("block.method", **pane, method="write", args=dict(data="END"))
            for _ in range(200):
                data = out.read_bytes()
                if data.endswith(b"END"):
                    break
                time.sleep(.01)
            assert data == b"\x1b[O\x1b[I\x1b[O\x1b[IyyyyzEND", data
            print(Path(server).name, "delivered typed input and dispatched Lua presses and repeats once.")


def block_events(executable):
    results = {}
    for mode in ("normal", "drag", "motion", "pixels"):
        with endpoint(executable) as lab:
            out = lab.home / mode
            lab("new", mode, "--shell=none", "--", sys.executable, "-c", COLLECT, str(out), mode)
            cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
            with bridge(cmd, lab.env, raw=True) as (send, _):
                sid = send("session.list")["sessions"][0]["session_id"]
                window = send("session.attach", session_id=sid)["view"]["windows"][0]
                bid = window["focused_block_id"]
                pane = dict(session_id=sid, block_id=bid)
                send("session.own_block", session_id=sid, mode="request", block_ids=[bid])
                send("block.method", **pane, method="resize",
                     args=dict(columns=80, rows=25, cell_width_px=10, cell_height_px=20))
                for _ in range(250):
                    state = send("block.method", **pane, method="modes", args={})
                    if out.exists() and any(m["number"] == 1004 and m["set"] for m in state["modes"]):
                        break
                    time.sleep(0.01)
                else:
                    raise AssertionError("raw event fixture did not enable focus tracking")

                def event(name, **payload):
                    assert send("block.event", **pane, event=dict(type=name, payload=payload)) == {}

                for action in ("in", "out", "out", "in", "in"):
                    event("focus", action=action)
                event("paste", text="abc")
                event("key", key="key_d", action="press", text="d")
                event("mouse", action="press", button="left", x=2, y=1)
                event("mouse", action="motion", button="left", x=2, y=1)
                event("mouse", action="motion", button="left", x=3, y=1)
                event("mouse", action="release", button="left", x=3, y=1)
                event("mouse", action="motion", x=4, y=2)
                event("mouse", action="motion", x=4, y=2)
                event("mouse", action="press", button="four", x=5, y=2, mods="ctrl+shift")
                event("mouse", action="press", button="right", x=80, y=2)
                for dx, dy in [(0, 0), (.1, -2), (1, 1), (-9, 1), (20, -1), (0, -0.01)]:
                    event("wheel", x=3, y=5, delta_x=dx, delta_y=dy, mods="ctrl+alt+shift")
                event("wheel", x=-1, y=0, delta_y=-1)
                event("wheel", x=80, y=1, delta_y=1)
                event("wheel", delta_y=100)
                for invalid in [[], {"x": .5}, {"mods": 7}, {"delta_x": {}}, {"delta_y": "3"}]:
                    token = send.start("block.event", **pane, event=dict(type="wheel", payload=invalid))
                    send.finish(token, "bad_request")
                send("block.method", **pane, method="write", args=dict(data="END"))
                for _ in range(200):
                    data = out.read_bytes()
                    if data.endswith(b"END"):
                        break
                    time.sleep(0.01)
                assert data.startswith(b"\x1b[O\x1b[I\x1b[200~abc\x1b[201~d") and data.endswith(b"END"), data
                assert b"\x1b[<0;3;2M" in data or mode == "pixels" and b"\x1b[<0;25;30M" in data, data
                results[mode] = data
    return results


if __name__ == "__main__":
    input_actions(REX)
    input_actions(SAURUS)
    expected, actual = block_events(REX), block_events(SAURUS)
    assert expected == actual, (expected, actual)
    print("Focus, paste, key, mouse and wheel bytes matched across four terminal modes.")
    for cli, server in [(REX, REX), (SAURUS, SAURUS), (SAURUS, REX), (REX, SAURUS)]:
        exercise(cli, server)
    reference, local = forwarded_keys(REX), forwarded_keys(SAURUS)
    differences = [(a, b[-1]) for a, b in zip(reference, local) if a != b]
    assert reference == local, differences
    print(len(local), "individual client.key events matched Rex on a raw PTY.")
    if os.environ.get("SAURUS_PORTABLE"):
        exercise(SAURUS, os.environ["SAURUS_PORTABLE"])
