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
if sys.argv[2] == "pointer":
    os.write(1, b"".join(b"\x1b[?" + n.encode() + b"h" for n in sys.argv[3:] + ["1004"]))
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


def send_text(server):
    """Compare accepted bytes and rejections, including a server without terminal.input."""
    cases = [
        ([], b""), ([""], b"ignored"), (["-"], b"ignored"), (["one", "two"], b""),
        ([], b"\n"), ([], b"\r\n"), ([], b"\r"), ([], b"x\r\r\n"), ([], b"x\n\n"),
        ([], b"\0hi"), (["--", "--send"], b""), (["y", "--", "x"], b""),
        (["one\nα\x03\x1b\n"], b""),
    ]
    with endpoint(server) as lab:
        revision = json.loads(lab("api", "call", "server.version", "{}"))["api_revision"]
        for mode in ("plain", "bracketed", "kitty"):
            out = lab.home / (mode + ".log")
            row = json.loads(lab("new", mode, "--json", "--shell=none", "--",
                                 sys.executable, "-I", "-c", COLLECT, str(out), mode))
            bid = row["initial_windows"][0]["block_ids"][0]
            for _ in range(300):
                if out.exists():
                    break
                time.sleep(.01)
            assert out.exists()

            def run(cli, args, data=b""):
                result = subprocess.run([cli, "-S", lab.address, "--autostart=false", "send", "-b", bid, *args],
                                        input=data, cwd=lab.home, env=lab.env, capture_output=True, timeout=8)
                return result.returncode, result.stderr.partition(b"\n")[0]

            def collect(cli):
                start = out.stat().st_size
                results = [run(cli, flags + args, data)
                           for flags in ([], ["--submit"]) for args, data in cases]
                # A raw marker also detects stray Enter events after a rejected submission.
                assert run(cli, ["<end-of-send-test>"]) == (0, b"")
                for _ in range(150):
                    content = out.read_bytes()[start:]
                    if content.endswith(b"<end-of-send-test>"):
                        return results, content
                    time.sleep(.01)
                raise TimeoutError((mode, Path(cli).name))

            expected = collect(REX)
            assert expected[0][0][0] == 2 and expected[0][-1][0] == 0
            actual = collect(SAURUS)
            assert actual == expected, (mode, revision, actual, expected)
            print(Path(server).name, revision, mode, "matched", len(actual[0]), "send cases and PTY bytes.")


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
            if exe == SAURUS:
                # The server pastes all attachments in one operation. Only
                # the directories vary between the two server implementations.
                names = [f"{mode}.png", f"{mode} π's $(1)!.jpg"]
                for name in names:
                    (test.home / name).write_bytes(b"data")
                run("insert", "-s", session["session_id"], "-b", key, "--", *names)
                uploads = test.home / "state/uploads"
                first, second = (next(uploads.rglob(name)) for name in names)
                escaped = f"{first} {second.parent}/{mode}\\ π\\'s\\ \\$\\(1\\)\\!.jpg "
                check(pasted(escaped.encode()))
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
        ("key_y", "shift", "A", 97, "shift"),
        ("key_a", "ctrl+shift", "A", 97, "shift"),
        ("key_y", "ctrl", "я", 1103),
        ("key_y", "shift", "a界", 97),
        ("key_e", "", "e\u0301", 101),
        ("key_a", "alt", "å", 97, "alt", "repeat"),
        ("key_a", "super", "a", 97, "", "release"),
        ("control_left", "ctrl", "", 0),
        ("shift_right", "shift", "", 0, "", "release"),
        ("tab", "shift", "", 0),
        ("backspace", "ctrl", "", 0),
        ("numpad_1", "num_lock", "1", 49),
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


def wait_for_modes(send, pane, out):
    for _ in range(250):
        state = send("block.method", **pane, method="modes", args={})
        if out.exists() and any(m["number"] == 1004 and m["set"] for m in state["modes"]):
            return state
        time.sleep(.01)
    raise AssertionError("raw event fixture did not enable focus tracking")


def focus_reports(server):
    with endpoint(server) as lab:
        def program(name, mode="pointer"):
            return ["--shell=none", "--", sys.executable, "-c", COLLECT, str(lab.home / name), mode]

        initial = json.loads(lab("new", "Focus", "--json", *program("left")))
        sid = initial["session_id"]
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (send, _):
            def register(name, bid, session=sid):
                pane = dict(session_id=session, block_id=bid)
                wait_for_modes(send, pane, lab.home / name)
                return pane

            def focus(pane):
                send("session.focus_block", **pane)

            def event(pane, action):
                send("block.event", **pane, event=dict(type="focus", payload=dict(action=action)))

            def check(name, pane, expected):
                # A marker on the same input queue makes missing and duplicate
                # reports observable without a timing assumption.
                send("block.method", **pane, method="write", args=dict(data="!"))
                for _ in range(200):
                    data = (lab.home / name).read_bytes()
                    if data.endswith(b"!"):
                        break
                    time.sleep(.01)
                want = b"".join(b"\x1b[" + c.encode() for c in expected) + b"!"
                assert data == want, (name, data, want)

            send("session.attach", session_id=sid)
            left = register("left", initial["initial_windows"][0]["block_ids"][0])
            split = json.loads(lab("split", "-b", left["block_id"], "--json", *program("right")))
            right = register("right", split["block_ids"][0])
            focus(right)
            focus(left)
            focus(left)
            event(left, "out")
            focus(left)
            focus(right)
            event(right, "in")
            lab("window", "new", "bg", "-s", sid, "--focus=false", *program("tab"))
            tab = register("tab", send("session.view", session_id=sid)["windows"][1]["focused_block_id"])
            other = json.loads(lab("new", "Other", "--json", *program("other")))
            send("session.attach", session_id=other["session_id"])
            independent = register("other", other["initial_windows"][0]["block_ids"][0], other["session_id"])
            focus(tab)
            focus(independent)
            focus(tab)
            send("block.close", **tab, undoable_for_secs=30)
            send("client.undo_close")
            focus(right)
            check("left", left, "OIO")
            check("right", right, "OIOIOI")
            check("tab", tab, "IO")
            check("other", independent, "")
            # A plain terminal must never receive unsolicited escape sequences.
            plain = json.loads(lab("split", "-b", right["block_id"], "--json", *program("plain", "plain")))
            silent = dict(session_id=sid, block_id=plain["block_ids"][0])
            for _ in range(200):
                if (lab.home / "plain").exists():
                    break
                time.sleep(.01)
            focus(right)
            focus(silent)
            check("plain", silent, "")
    print(Path(server).name, "reported pane, window and undo transitions once per session.")


def pointer_moves():
    # The original single-byte format ends at cell 222. UTF-8 switches
    # to multibyte coordinates at 95. Both boundaries matter on wide screens.
    for x in (0, 1, 60, 94, 95, 96, 98, 120, 126, 127, 188, 220, 221, 222, 223, 224, 230, 249, 250, -1):
        yield dict(action="press", button="left", x=x, y=1)
    for i, button in enumerate(("left", "middle", "right", "four", "five", "six", "seven", "eight",
                                "nine", "ten", "eleven", "twelve", "none", "unknown", "")):
        for action in ("press", "motion", "motion", "release"):
            yield dict(action=action, button=button, x=i, y=2 if action == "motion" else 3)
    for i, mods in enumerate(("ctrl+alt", "shift", "alt", "ctrl", "super", "shift+ctrl+alt", "option",
                              "control", "cmd", "meta", "a", "CTRL", "Shift", "ctrl+bogus")):
        for action in ("press", "release"):
            yield dict(action=action, button="right", x=i, y=1, mods=mods)
        yield dict(delta_y=5, x=i, y=2, mods=mods)
    for dx, dy in ((1, 0), (0, 1), (-1, 0), (0, -1)):
        yield dict(delta_x=dx, delta_y=dy, mods="shift+alt")
    for x, y in [(-1, 0), (0, -1), (-5, -5), (250, 1), (251, 23), (3, 43), (251, 48), (0, 0), (249, 42), (0, 16)]:
        for action in (0, 2, 1):
            yield dict(action=action, button="right", x=x, y=y)
    for action in ("0", "2", "1"):
        for button in ("left", "right", "none", "ten", "bogus", "nine", "unknown"):
            yield dict(action=action, button=button, x=4, y=2)


def pointer_reports(server, modes):
    with endpoint(server) as lab:
        out = lab.home / "pointer"
        created = json.loads(lab("new", "pointer", "--json", "--shell=none", "--",
                                 sys.executable, "-c", COLLECT, str(out), "pointer", *map(str, modes)))
        sid = created["session_id"]
        bid = created["initial_windows"][0]["block_ids"][0]
        pane = dict(session_id=sid, block_id=bid)
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (send, _), bridge(cmd, lab.env, raw=True) as (peer, _):
            for client in (send, peer):
                client("session.attach", session_id=sid)
            send("session.own_block", session_id=sid, mode="request", block_ids=[bid])

            def resize(cols, w):
                send("block.method", **pane, method="resize",
                     args=dict(columns=cols, rows=43, cell_width_px=w, cell_height_px=17))

            resize(250, 9)
            wait_for_modes(send, pane, out)
            calls = []

            def report(client, payload):
                kind = "wheel" if "delta_y" in payload else "mouse"
                client("block.event", **pane, event=dict(type=kind, payload=payload))
                calls.append(payload)
                # Always delimit even a suppressed event. An extra byte on
                # one client must not hide a missing report on the other.
                send("block.method", **pane, method="write", args=dict(data="~END~"))

            for event in pointer_moves():
                report(send, event)
            motion = dict(action="motion", button="right", x=6, y=7)
            for client in (send, peer, peer, send):
                report(client, motion)
            for cols, cell in [(250, 9), (250, 11), (250, 11), (190, 11), (190, 11)]:
                resize(cols, cell)
                report(send, motion)
            report(send, dict(button="left", x=1, y=1, mods="shift"))
            report(send, dict(action="motion", button="left", x=2, y=1, mods="shift"))
            report(send, dict(action="release", button="left", x=3, y=1, mods="shift"))
            for _ in range(200):
                parts = out.read_bytes().split(b"~END~")
                if len(parts) == len(calls) + 1:
                    break
                time.sleep(.01)
            assert len(parts) == len(calls) + 1 and not parts[-1] and any(parts), modes
            return list(zip(calls, parts[:-1]))


def compare_pointers(servers):
    cases = [(tracking,) + fmt for tracking in (9, 1000, 1002, 1003)
             for fmt in ((), (1005,), (1006,), (1015,), (1016,))]
    # The last mode set determines how events are encoded.
    cases.extend([(1003, 1000, 1006), (9, 1003, 1006), (1003, 1016, 1006), (1003, 1006, 1005)])
    count = 0
    for modes in cases:
        reference = pointer_reports(REX, modes)
        for server in servers:
            local = pointer_reports(server, modes)
            assert len(reference) == len(local)
            for i, (want, got) in enumerate(zip(reference, local)):
                assert want == got, (server, modes, i, want, got)
        count += len(reference)
    print(f"{count} pointer reports matched Rex in {len(cases)} mode combinations on {len(servers)} server builds.")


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
            wait_for_modes(send, pane, out)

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
                wait_for_modes(send, pane, out)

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
    builds = [SAURUS]
    if os.environ.get("SAURUS_PORTABLE"):
        builds.append(os.environ["SAURUS_PORTABLE"])
    for server in [REX, *builds]:
        send_text(server)
    if os.environ.get("SAURUS_LEGACY_REX"):
        send_text(os.environ["SAURUS_LEGACY_REX"])
    for server in [REX, *builds]:
        focus_reports(server)
    compare_pointers(builds)
    input_actions(REX)
    expected = block_events(REX)
    reference = forwarded_keys(REX)
    for server in builds:
        input_actions(server)
        actual = block_events(server)
        assert expected == actual, (server, expected, actual)
        print(server, "matched focus, paste, key, mouse and wheel bytes across four terminal modes.")
        local = forwarded_keys(server)
        differences = [(a, b[-1]) for a, b in zip(reference, local) if a != b]
        assert reference == local, (server, differences)
        print(server, "matched Rex on", len(local), "individual client.key events on a raw PTY.")
    for cli, server in [(REX, REX), (SAURUS, SAURUS), (SAURUS, REX), (REX, SAURUS)]:
        exercise(cli, server)
    if os.environ.get("SAURUS_PORTABLE"):
        exercise(SAURUS, os.environ["SAURUS_PORTABLE"])
