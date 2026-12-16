#!/usr/bin/env python3
"""Check terminal stream metadata against private Rex and Saurus servers.

Requires websocket-client. No personal server or interactive shell is used.
"""

from base64 import urlsafe_b64decode
from contextlib import closing
import json
from pathlib import Path
import socket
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

            def attach():
                protocol = "rex.data.terminal.v1"
                ticket = a("data.connect", **pane, data_ref_id="terminal", subprotocol=protocol)["ticket"]
                sock = socket.socket(socket.AF_UNIX)
                sock.connect(str(lab.home / "server.sock"))
                ws = websocket.create_connection("ws://localhost/api/data", socket=sock, timeout=4,
                                                 suppress_origin=True, subprotocols=[protocol])
                ws.send_binary(b"\x01" + urlsafe_b64decode(ticket + "=="))
                greeting = ws.recv()
                assert len(greeting) == 32 and greeting[0] == 0x81
                nonce = int.from_bytes(greeting[24:], "little")
                assert nonce
                prefix = f"\033_rex1;{nonce};".encode()
                snapshot = ws.recv()
                assert snapshot.startswith(b"GHOSTSNP")
                while prefix not in snapshot:
                    snapshot += ws.recv()
                return ws, prefix, snapshot[snapshot.index(prefix):]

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
            ws, prefix, initial = attach()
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
            ws, prefix, initial = attach()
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
            ws, prefix, initial = attach()
            with closing(ws):
                assert first == a("session.attach", session_id=sid)["client_id"]
                assert messages(initial, prefix) == [grid(100, 18, first), dict(type="theme", **theme)]
                assert echo("1;2;3mresumed") == b"1;2;3mresumed"
        print(f"{Path(server).name} matched snapshot, cell sizes, themes, two-owner order and VT boundaries.")


if __name__ == "__main__":
    for exe in REX, SAURUS:
        check(exe)
