#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["websocket-client==1.8.0"]
# ///
"""Check terminal stream metadata against private Rex and Saurus servers.

Requires websocket-client. No personal server or interactive shell is used.
"""

from base64 import urlsafe_b64decode
from contextlib import closing, contextmanager, ExitStack
import json
from pathlib import Path
import socket
import sys
import time

import websocket

from compare import endpoint, REX, SAURUS
from reverse import bridge


def messages(data, prefix):
    events = []
    while data:
        assert data.startswith(prefix), data[:100]
        payload, end, data = data[len(prefix):].partition(b"\x1b\\")
        assert end
        events.append(json.loads(payload))
    return events


def launch_defaults(server):
    # Run before any desktop connects or sends a live resize or theme.
    probe = r"""
import fcntl, json, os, select, struct, termios, time, tty
tty.setraw(0)
size = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, b"\0"*8))
os.write(1, b"\x1b]10;?\x07\x1b]11;?\x07\x1b]12;?\x07\x1b]4;1;?\x07\x1b[?996n\x1b[16t\x1b[18t")
reply = b""
end = time.monotonic() + 3
while not reply.endswith(b"\x1b[8;31;109t") and select.select([0], [], [], max(0, end-time.monotonic()))[0]:
    reply += os.read(0, 2048)
with open("result.tmp", "w") as out:
    json.dump([size, reply.decode("ascii")], out)
os.rename("result.tmp", "result")
time.sleep(15)
"""
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True,
    ) as (send, _):
        size = dict(columns=109, rows=31, cell_width_px=14, cell_height_px=28)
        theme = dict(foreground="#557788", background="#FFEEDD", cursor="113355",
                     palette=["1=113355"], scheme="light")
        options = dict(shell="none", command=[sys.executable, "-I", "-c", probe],
                       cwd=str(lab.home), theme=theme, size=size)
        layout = dict(block=dict(flavor="com.superlogical.terminal.shell", options=options))
        created = send("session.create", initial_windows=[dict(layout=layout)])
        result = lab.home / "result"
        deadline = time.monotonic() + 6
        while not result.exists() and time.monotonic() < deadline:
            time.sleep(.01)
        grid, reply = json.loads(result.read_text())
        assert grid == [31, 109, 1526, 868], grid
        assert reply == ("\x1b]10;rgb:5555/7777/8888\x07\x1b]11;rgb:ffff/eeee/dddd\x07"
                         "\x1b]12;rgb:1111/3333/5555\x07\x1b]4;1;rgb:1111/3333/5555\x07"
                         "\x1b[?997;2n\x1b[6;28;14t\x1b[8;31;109t"), repr(reply)
        sid = created["session_id"]
        bid = created["initial_windows"][0]["block_ids"][0]
        send("session.attach", session_id=sid)
        ws, prefix, snapshot = attach(lab, send, dict(session_id=sid, block_id=bid))
        with closing(ws):
            events = messages(snapshot, prefix)
            assert events == [dict(type="resize", cols=109, rows=31, cell_width_px=14,
                                   cell_height_px=28, owner=None), dict(type="theme", **theme)], events
        print(f"{Path(server).name} answered initial color and size queries before the first attach.")


def attach(lab, a, pane):
    protocol = "rex.data.terminal.v1"
    ticket = a("data.connect", **pane, data_ref_id="terminal", subprotocol=protocol)["ticket"]
    return open_stream(lab, protocol, ticket)


def greeting(lab, protocol, hello, *, reject=None):
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(str(lab.home / "server.sock"))
    ws = websocket.create_connection("ws://localhost/api/data", socket=sock, timeout=4,
                                     suppress_origin=True, subprotocols=[protocol])
    ws.settimeout(4)
    ws.send_binary(hello)
    greeting = ws.recv()
    if reject is not None:
        with closing(ws):
            assert greeting == bytes([0x82, reject]), greeting
            expect_close(ws, 1002 if reject == 5 else 1008, b"data handshake rejected")
        return
    assert len(greeting) == 32 and greeting[0] == 0x81
    assert any(greeting[1:17]) and int.from_bytes(greeting[20:24], "little") == 60000
    return ws, greeting


def open_stream(lab, protocol, ticket, *, reject=None, unavailable=False):
    result = greeting(lab, protocol, b"\x01" + urlsafe_b64decode(ticket + "=="), reject=reject)
    if reject is not None:
        return
    ws, welcome = result
    if unavailable:
        with closing(ws):
            expect_close(ws, 1008, b"data provider unavailable")
        return
    nonce = int.from_bytes(welcome[24:], "little")
    assert nonce
    prefix = f"\033_rex1;{nonce};".encode()
    snapshot = ws.recv()
    assert snapshot.startswith(b"GHOSTSNP")
    while prefix not in snapshot:
        snapshot += ws.recv()
    return ws, prefix, snapshot[snapshot.index(prefix):]


def check(server):
    with endpoint(server) as lab:
        lab("new", "grid", "--shell=none", "--", "/bin/sh", "-c",
            "stty raw -echo; printf ready; exec /bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        for _ in range(50):
            if "ready" in lab("capture", "-b", bid, "--trim"):
                break
            time.sleep(.02)
        else:
            raise TimeoutError("fixture did not enter raw mode")
        pane = dict(session_id=sid, block_id=bid)
        command = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(command, lab.env, raw=True) as (a, _), bridge(command, lab.env, raw=True) as (b, _):
            first = a("session.attach", session_id=sid)["client_id"]
            second = b("session.attach", session_id=sid)["client_id"]
            assert first and second and first != second

            def resize(send, cols, width):
                send("block.method", **pane, method="resize",
                     args=dict(columns=cols, rows=26, cell_width_px=width, cell_height_px=32))

            def take(send):
                send("session.own_block", session_id=sid, block_ids=[bid], mode="take")

            def grid(cols, width, owner):
                return dict(type="resize", cols=cols, rows=26, cell_width_px=width,
                            cell_height_px=32, owner=owner)

            def echo(text, initial=b""):
                a("block.method", **pane, method="write", args={"data": text})
                data = initial
                while not data.endswith(text[-1:].encode()):
                    data += ws.recv()
                return data

            def expect(*events, initial=b""):
                # The byte echoed by cat is a fence for all preceding events.
                actual = messages(echo("Q", initial)[:-1], prefix)
                assert actual == list(events), (actual, events)

            theme = dict(foreground="A1CEE2", background="3221BE", cursor="AACCEE",
                         scheme="light", palette=["1=888899", "2=feac00"])
            alternate = dict(foreground="#0011aa")
            ws, prefix, initial = attach(lab, a, pane)
            with closing(ws):
                expect(dict(type="resize", cols=80, rows=24, cell_width_px=8, cell_height_px=16,
                            owner=None), initial=initial)
                take(a)
                expect()
                resize(a, 85, 15)
                expect(grid(85, 15, first))
                resize(a, 85, 18)
                expect(grid(85, 18, first))
                for _ in range(2):
                    a("block.method", **pane, method="set_theme", args=theme)
                    expect(dict(type="theme", **theme))
                b("block.method", **pane, method="set_theme", args=alternate)
                expect()
            previous = prefix
            ws, prefix, initial = attach(lab, a, pane)
            with closing(ws):
                assert prefix != previous
                expect(grid(85, 18, first), dict(type="theme", **theme), initial=initial)
                resize(b, 85, 18)
                expect()
                take(b)
                expect(dict(type="theme", **alternate))
                resize(b, 90, 15)
                expect(grid(90, 15, second))
                take(a)
                expect(grid(85, 18, first), dict(type="theme", **theme))
                for args in ({"scheme": "dark"}, {"background": "#abcdef"}, {}):
                    a("block.method", **pane, method="set_theme", args=args)
                    expect(dict(type="theme", **args))
                for index, (start, end) in enumerate((
                    ("\033[48;2;23;", "33;43m"), ("\033]2;title", " here\007"),
                    ("\033[4", "1m"), ("\033_test", "\033\\"),
                )):
                    assert echo(start) == start.encode()
                    resize(a, 80 + index, 15)
                    a("block.method", **pane, method="set_theme", args=alternate)
                    resize(a, 90 + index, 15)
                    a("block.method", **pane, method="set_theme", args=theme)
                    result = echo(end + "TAIL")
                    assert result.startswith(end.encode()) and result.endswith(b"TAIL"), result
                    assert messages(result[len(end):-4], prefix) == [
                        dict(type="theme", **alternate), grid(90 + index, 15, first), dict(type="theme", **theme)
                    ]
                assert echo("\033[48;2;") == b"\033[48;2;"
                start = time.monotonic()
                resize(a, 100, 18)
                opcode, frame = ws.recv_data_frame()
                assert opcode == websocket.ABNF.OPCODE_CLOSE
                assert int.from_bytes(frame.data[:2], "big") == 1013
                assert frame.data[2:] == b"data reconnect required"
                assert .18 <= time.monotonic() - start < 2
                assert a("block.method", **pane, method="size", args={})["columns"] == 100
            ws, prefix, initial = attach(lab, a, pane)
            with closing(ws):
                assert first == a("session.attach", session_id=sid)["client_id"]
                assert messages(initial, prefix) == [grid(100, 18, first), dict(type="theme", **theme)]
                assert echo("1;2;3mresumed") == b"1;2;3mresumed"
        print(f"{Path(server).name} matched snapshot, cell sizes, themes, two-owner order and VT boundaries.")


@contextmanager
def watched(server, script="exec /bin/cat", flags=()):
    with endpoint(server) as lab, ExitStack() as stack:
        row = json.loads(lab("new", "watch", "--json", "--shell=none", *flags,
                             "--", "/bin/sh", "-c", "stty raw -echo; printf ready; " + script))
        sid = row["session_id"]
        window = row["initial_windows"][0]
        bid = window["block_ids"][0]
        pane = dict(session_id=sid, block_id=bid)
        for _ in range(100):
            if "ready" in lab("capture", "-b", bid, "--trim"):
                break
            time.sleep(.02)
        else:
            raise TimeoutError("waiting for the shell")
        viewers = []
        for _ in range(2):
            cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
            send, _ = stack.enter_context(bridge(cmd, lab.env, raw=True))
            send("session.attach", session_id=sid)
            ws, prefix, _ = attach(lab, send, pane)
            stack.callback(ws.close)
            viewers.append((send, ws, prefix))
        yield lab, pane, window["window_id"], viewers


def expect_close(ws, code, reason):
    opcode, frame = ws.recv_data_frame()
    assert opcode == websocket.ABNF.OPCODE_CLOSE, frame.data[:120]
    assert frame.data == code.to_bytes(2, "big") + reason, frame.data


def closures(server):
    for method in ("block.close", "session.close_window", "session.destroy"):
        for undo in (False, True):
            with watched(server) as (lab, pane, wid, viewers):
                a, _, _ = viewers[0]
                sid = pane["session_id"]
                target = dict(session_id=sid)
                if method == "block.close":
                    target.update(pane)
                elif method == "session.close_window":
                    target["window_id"] = wid
                if undo:
                    target["undoable_for_secs"] = 15
                a(method, **target)
                for _, ws, _ in viewers:
                    if undo and method == "session.destroy":
                        expect_close(ws, 1001, b"data provider canceled")
                    else:
                        expect_close(ws, 4000, b"block closed")
                if undo:
                    assert a("client.undo_close")["session_id"] == sid
                    a("session.attach", session_id=sid)
                    stream, _, _ = attach(lab, a, pane)
                    with closing(stream):
                        a("block.method", **pane, method="write", args={"data": "Q"})
                        assert stream.recv() == b"Q"
    with watched(server) as (_, pane, _, viewers):
        (a, first, _), (b, second, _) = viewers
        a("session.detach", session_id=pane["session_id"])
        expect_close(first, 1001, b"data provider canceled")
        b("block.method", **pane, method="write", args={"data": "Q"})
        assert second.recv() == b"Q"
    print(f"{Path(server).name} closed two watchers, restored each undo and detached one viewer independently.")


def transfer(server):
    with watched(server) as (lab, pane, wid, viewers):
        (a, first, _), (b, second, _) = viewers
        other = json.loads(lab("new", "other", "--shell=none", "--json", "--", "/bin/cat"))["session_id"]
        b("session.attach", session_id=other)
        protocol = "rex.data.terminal.v1"
        old = b("data.connect", **pane, data_ref_id="terminal", subprotocol=protocol)
        a("session.transfer_window", session_id=pane["session_id"], window_id=wid, to_session_id=other)
        for ws in (first, second):
            expect_close(ws, 4000, b"block closed")
        open_stream(lab, protocol, old["ticket"], reject=3)
        moved = dict(session_id=other, block_id=pane["block_id"])
        stream, _, _ = attach(lab, b, moved)
        with closing(stream):
            b("block.method", **moved, method="write", args={"data": "Q"})
            assert stream.recv() == b"Q"
    print(f"{Path(server).name} retired the original streams and accepted input on the moved tab.")


def child_exit(server):
    # A marker is scoped to one connection. It must follow the final PTY
    # bytes, even when a child leaves the parser inside an escape sequence.
    for text, expected in (("plain", b"plain"), (r"\033[38;5;", b"\x1b[38;5;\x18"),
                           (r"\033]2;unfinished", b"\x1b]2;unfinished\x18"),
                           (r"\347\225", b"\xe7\x95\x18")):
        with watched(server, "read key; printf '" + text + "'; exit 0") as (_, pane, _, viewers):
            viewers[0][0]("block.method", **pane, method="write", args={"data": "exit\n"})
            for _, ws, prefix in viewers:
                chunks = bytearray()
                while True:
                    opcode, frame = ws.recv_data_frame()
                    if opcode == websocket.ABNF.OPCODE_CLOSE:
                        assert frame.data == (4000).to_bytes(2, "big") + b"block closed"
                        break
                    assert opcode == websocket.ABNF.OPCODE_BINARY
                    chunks.extend(frame.data)
                assert chunks.startswith(expected + prefix), chunks
                assert messages(chunks[len(expected):], prefix) == [{"type": "child_exited", "exit_code": 0}]

    with watched(server, "read key; exit 7", ["--keep-open"]) as (lab, pane, _, viewers):
        a, _, _ = viewers[0]
        a("block.method", **pane, method="write", args={"data": "exit\n"})
        status = dict(type="child_exited", exit_code=7)
        for _, ws, prefix in viewers:
            assert messages(ws.recv(), prefix) == [status]
        # A completely new viewer must receive the status too. Don't rely
        # on seeing a new event on the control socket after joining.
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (c, _):
            c("session.attach", session_id=pane["session_id"])
            stream, prefix, data = attach(lab, c, pane)
            with closing(stream):
                while data.count(prefix) < 2:
                    data += stream.recv()
                resize, exited = messages(data, prefix)
                assert resize["type"] == "resize" and exited == status
        a("block.close", **pane)
        for _, ws, _ in viewers:
            expect_close(ws, 4000, b"block closed")
    print(f"{Path(server).name} delivered final output, canceled partial sequences and replayed a retained exit.")


def display_tickets(server):
    protocol = "rex.data.terminal.v1"
    with watched(server) as (lab, pane, _, viewers):
        (a, original, _), (b, second, _) = viewers

        def ticket(name, proto=protocol):
            return a("data.connect", **pane, data_ref_id=name, subprotocol=proto)["ticket"]

        for invalid in ({"data_ref_id": ""}, {"data_ref_id": "界" * 86},
                        {"data_ref_id": "view", "subprotocol": "a b"},
                        {"data_ref_id": "view", "subprotocol": "x" * 129}):
            a.finish(a.start("data.connect", **pane, **invalid), "bad_request")
        duplicate = ticket("terminal")
        open_stream(lab, protocol, duplicate, reject=2)
        open_stream(lab, protocol, duplicate, reject=1)
        open_stream(lab, protocol, ticket("other", "other.v1"), reject=7)
        # A valid but unsupported reference gets a welcome followed by
        # provider failure. Never deliver a snapshot on that channel.
        open_stream(lab, protocol, ticket("界" * 85 + "a"), unavailable=True)
        b("block.method", **pane, method="write", args={"data": "Q"})
        for stream in (original, second):
            assert stream.recv() == b"Q"
        detached, restored = ticket("terminal"), ticket("terminal")
        a("session.detach", session_id=pane["session_id"])
        expect_close(original, 1001, b"data provider canceled")
        a.finish(a.start("data.connect", **pane, data_ref_id="terminal"), "conflict")
        open_stream(lab, protocol, detached, reject=1)
        a("session.attach", session_id=pane["session_id"])
        held = ticket("terminal")
        a("block.close", **pane, undoable_for_secs=10)
        expect_close(second, 4000, b"block closed")
        open_stream(lab, protocol, held, reject=3)
        a("client.undo_close")
        stream, _, _ = open_stream(lab, protocol, restored)
        with closing(stream):
            a("block.method", **pane, method="write", args={"data": "X"})
            assert stream.recv() == b"X"
    print(f"{Path(server).name} matched named streams, duplicate and stale tickets, detach and Undo.")


def first_display(lab, a, pane, protocol):
    ticket = a("data.connect", **pane, data_ref_id="terminal", subprotocol=protocol)["ticket"]
    ws, welcome = greeting(lab, protocol, b"\x01" + urlsafe_b64decode(ticket + "=="))
    nonce = int.from_bytes(welcome[24:], "little")
    prefix = f"\033_rex1;{nonce};".encode()
    initial = ws.recv()
    assert initial.startswith(b"GHOSTSNP")
    while prefix not in initial:
        initial += ws.recv()
    return ws, welcome, len(initial)


def replace_display(server):
    protocol = "rex.data.terminal.v1"
    with watched(server) as (lab, pane, _, viewers), ExitStack() as stack:
        (a, original, _), (_, sibling, _) = viewers
        original.close()
        ws, welcome, offset = first_display(lab, a, pane, protocol)
        stack.callback(ws.close)

        def echo(text):
            a("block.method", **pane, method="write", args={"data": text})
            assert sibling.recv() == text.encode()
            assert ws.recv() == text.encode()
            return len(text.encode())

        def resume(delta=0):
            return b"\x02" + welcome[1:17] + (offset + delta).to_bytes(8, "little")

        # A mismatched protocol must leave the real stream and key usable.
        greeting(lab, "rex.data.bytes.v1", resume(), reject=7)
        for text in ("still connected", "\x1b[38;2;"):
            offset += echo(text)
            old, previous, hello = ws, welcome, resume()
            ws, welcome = greeting(lab, protocol, hello)
            stack.callback(ws.close)
            assert previous[1:17] != welcome[1:17] and previous[24:] == welcome[24:]
            assert ws.recv_data(control_frame=True) == (websocket.ABNF.OPCODE_PING, b"1")
            try:
                old.recv()
            except (websocket.WebSocketConnectionClosedException, ConnectionResetError):
                pass
            else:
                raise AssertionError("superseded display remained connected")
            greeting(lab, protocol, hello, reject=1)
        offset += echo("20;30;40mcontinued\x1b[0m")
        # Positions before or after the last complete frame retire this
        # stream only. Neither can safely continue the client's parser.
        for delta, reason in [(-1, 3), (1, 5)]:
            greeting(lab, protocol, resume(delta), reject=reason)
            greeting(lab, protocol, resume(), reject=3)
            ws, welcome, offset = first_display(lab, a, pane, protocol)
            stack.callback(ws.close)
            offset += echo("fresh")
        ws.close()
        greeting(lab, protocol, resume(), reject=3)
    print(f"{Path(server).name} replaced two live displays, preserved the other viewer and retired stale offsets.")


def resume_display(server):
    protocol = "rex.data.terminal.v1"
    with watched(server) as (lab, pane, _, viewers):
        (a, original, _), (_, sibling, _) = viewers
        original.close()
        ws, welcome, offset = first_display(lab, a, pane, protocol)

        def echo(text):
            a("block.method", **pane, method="write", args={"data": text})
            assert sibling.recv() == text.encode()

        for missed in ("first", "second"):
            echo("visible")
            assert ws.recv() == b"visible"
            offset += len("visible")
            ws.shutdown()  # No WebSocket close frame.
            time.sleep(.08)
            echo(missed)
            hello = b"\x02" + welcome[1:17] + offset.to_bytes(8, "little")
            ws, next_welcome = greeting(lab, protocol, hello)
            assert welcome[1:17] != next_welcome[1:17] and welcome[24:] == next_welcome[24:]
            welcome = next_welcome
            # The ping confirming resume can arrive either side of the backlog.
            frames = [ws.recv_data_frame(control_frame=True) for _ in range(2)]
            assert sorted(op for op, _ in frames) == [websocket.ABNF.OPCODE_BINARY, websocket.ABNF.OPCODE_PING]
            assert dict(frames)[websocket.ABNF.OPCODE_BINARY].data == missed.encode()
            offset += len(missed)
            echo("ok")
            assert ws.recv() == b"ok"
            offset += 2
            greeting(lab, protocol, hello, reject=1)
        ws.shutdown()
        time.sleep(.08)
        greeting(lab, protocol, b"\x02" + welcome[1:17] + (offset + 1).to_bytes(8, "little"), reject=5)
        fresh, _, _ = attach(lab, a, pane)
        with closing(fresh):
            echo("final")
            assert fresh.recv() == b"final"
    print(f"{Path(server).name} resumed twice at the exact byte, rotated keys and rejected a future offset.")


if __name__ == "__main__":
    for exe in REX, SAURUS:
        launch_defaults(exe)
        check(exe)
        closures(exe)
        transfer(exe)
        child_exit(exe)
        display_tickets(exe)
        replace_display(exe)
        resume_display(exe)
