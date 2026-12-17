"""Exercise live tunnel replacement and recovery on disposable local servers."""
from base64 import urlsafe_b64decode
from contextlib import closing, contextmanager
from pathlib import Path
import socket
import time
import uuid

import websocket

from check_events import Trace
from check_service_blocks import spec
from check_service_data import PROTOCOL, interrupt
from check_terminal_stream import expect_close, greeting
from compare import REX, SAURUS, endpoint
from reverse import bridge


def resume(welcome, position):
    return b"\x02" + welcome[1:17] + position.to_bytes(8, "little")


def replace(lab, previous, position, backlog=b"", *, canceled=False):
    ws, welcome = greeting(lab, PROTOCOL, resume(previous, position))
    assert welcome[1:17] != previous[1:17] and welcome[24:] == previous[24:]
    if canceled:
        # A canceled provider can close before the ping is scheduled.
        expect_close(ws, 1001, b"data provider canceled")
        ws.close()
        return
    # Bytes read while disconnected may reach the writer just before or
    # just after the resume ping. Require both before sending any more data.
    replay, ping = bytearray(), False
    while len(replay) < len(backlog) or not ping:
        kind, chunk = ws.recv_data(control_frame=True)
        if kind == websocket.ABNF.OPCODE_PING:
            assert chunk == b"1" and not ping
            ping = True
            continue
        assert kind == websocket.ABNF.OPCODE_BINARY and chunk, (kind, chunk[:120])
        replay.extend(chunk)
    assert bytes(replay) == backlog
    return ws, welcome


def replaced(ws):
    try:
        ws.recv()
    except (websocket.WebSocketConnectionClosedException, ConnectionResetError):
        return
    raise AssertionError("superseded connection still received data")


def check(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, wait), socket.socket(socket.AF_UNIX) as listener:
        trace = Trace(lab, send, wait, ("/bin/cat",))
        trace.events()
        trace.connect()
        block = spec(lab.home, "tunnel.dial")
        listener.bind(block["options"]["path"])
        listener.listen()
        listener.settimeout(4)
        tunnel, = trace.call("new_window", layout=dict(block=block))["block_ids"]

        @contextmanager
        def connect():
            ticket = trace.call("data.connect", block_id=tunnel, data_ref_id="conn:" + str(uuid.uuid4()),
                                subprotocol=PROTOCOL)["ticket"]
            ws, hello = greeting(lab, PROTOCOL, b"\x01" + urlsafe_b64decode(ticket + "=="))
            with closing(ws), listener.accept()[0] as peer:
                peer.settimeout(4)
                ws.send_binary(b"request")
                assert peer.recv(7, socket.MSG_WAITALL) == b"request"
                peer.sendall(b"first")
                assert ws.recv() == b"first"
                yield ws, hello, peer

        # No second connection to the destination. The server knows that
        # the request has been sent in full only after a binary half-close.
        with connect() as (first, hello, peer):
            greeting(lab, "rex.data.terminal.v1", resume(hello, 5), reject=7)
            first.send_binary(b"")
            assert peer.recv(1) == b""
            second, key = replace(lab, hello, 5)
            replaced(first)
            greeting(lab, PROTOCOL, resume(hello, 5), reject=1)
            peer.sendall(b"second")
            assert second.recv() == b"second"
            interrupt(second)
            time.sleep(.12)
            backlog = b"bytes while disconnected"
            peer.sendall(backlog)
            time.sleep(.12)
            third, last = replace(lab, key, 11, backlog)
            with closing(third):
                greeting(lab, PROTOCOL, resume(key, 11), reject=1)
                peer.sendall(b"third")
                peer.shutdown(socket.SHUT_WR)
                assert third.recv() == b"third" and third.recv() == b""
                expect_close(third, 1000, b"")
            greeting(lab, PROTOCOL, resume(last, 16 + len(backlog)), reject=3)

        for pos, reason in [(4, 3), (6, 5)]:
            with connect() as (ws, hello, peer):
                ws.send_binary(b"")
                assert peer.recv(1) == b""
                greeting(lab, PROTOCOL, resume(hello, pos), reject=reason)
                replaced(ws)
                greeting(lab, PROTOCOL, resume(hello, 5), reject=3)

        with connect() as (ws, hello, peer):
            # The other direction has no acknowledgement offset. A retry
            # must not concatenate two senders' bytes into one request.
            replace(lab, hello, 5, canceled=True)
            replaced(ws)
            assert peer.recv(1) == b""

        print(f"{Path(server).name} kept the half-closed tunnel, replayed missed bytes and rejected unsafe retries.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
