"""Exercise live tunnel replacement and recovery on disposable local servers."""
from base64 import urlsafe_b64decode
from contextlib import closing, contextmanager, ExitStack
from pathlib import Path
import socket
import threading
import time
import uuid

import websocket

from check_events import Trace
from check_forward_recovery import disconnected, pair, process, wait_for
from check_remote_latency import delayed
from check_rex_desktop import wait_for as wait_until
from check_service_blocks import spec
from check_service_data import PROTOCOL, interrupt
from check_session_traffic import Meter
from check_terminal_stream import expect_close, greeting
from compare import REX, SAURUS, endpoint
from reverse import bridge


def resume(welcome, position):
    return b"\x02" + welcome[1:17] + position.to_bytes(8, "little")


def reopen(lab, previous, position):
    ws, welcome = greeting(lab, PROTOCOL, resume(previous, position))
    assert welcome[1:17] != previous[1:17] and welcome[24:] == previous[24:]
    return ws, welcome


def replace(lab, previous, position, backlog=b"", *, canceled=False):
    ws, welcome = reopen(lab, previous, position)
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


def files(lab, trace):
    # Terminal downloads and archive uploads share the transport, with
    # different meanings for the empty binary message in each direction.
    fs, = trace.call("new_window", layout=dict(block=spec(lab.home, "fs.fs")))["block_ids"]

    def transfer(provider, direction, **args):
        args["ref"] = direction + ":" + str(uuid.uuid4())
        ticket = trace.call("block.method", block_id=provider,
                            method=direction + "_begin", args=args)["ticket"]
        return greeting(lab, PROTOCOL, b"\x01" + urlsafe_b64decode(ticket + "=="))

    dest = lab.home / "intact.bin"
    dest.write_bytes(b"previous")
    for bid, args in [(fs, dict(entries=1, roots=1, path=str(dest))),
                      (trace.bid, dict(name="paste.bin"))]:
        for offset in (0, 1):
            ws, key = transfer(bid, "upload", size=8192, **args)
            with closing(ws):
                if bid == fs:
                    assert ws.recv() == b""
                ws.send_binary(b"x" * 16)
                if offset:
                    greeting(lab, PROTOCOL, resume(key, offset), reject=5)
                else:
                    new, welcome = greeting(lab, PROTOCOL, resume(key, 0))
                    with closing(new):
                        assert key[1:17] != welcome[1:17] and key[24:] == welcome[24:]
                        if bid == fs:
                            assert new.recv() == b""
                        expect_close(new, 1001, b"data provider canceled")
                replaced(ws)
                assert dest.read_bytes() == b"previous"

    # Unix send buffers differ. Find the last complete WebSocket message
    # under backpressure from an independent copy of the exact same file.
    # Supersede a second live connection at that boundary, reconstruct
    # the file, and check the entire body for skipped or duplicated data.
    src = lab.home / "large.bin"
    data = bytes((i % 251 for i in range(32768)))
    content = b"".join(i.to_bytes(4, "little") + data[4:] for i in range(256))
    src.write_bytes(content)

    def blocked():
        ws, hello = transfer(trace.bid, "download", path=str(src))
        received = bytearray()
        while len(received) < 98304:
            chunk = ws.recv()
            assert chunk
            received.extend(chunk)
        time.sleep(.1)
        return ws, hello, received

    def drain(ws, received):
        try:
            while True:
                chunk = ws.recv()
                assert chunk
                received.extend(chunk)
        except (websocket.WebSocketConnectionClosedException, ConnectionResetError):
            return len(received)

    ws, hello, received = blocked()
    with closing(ws):
        greeting(lab, PROTOCOL, resume(hello, len(content) + 1), reject=5)
        offset = drain(ws, received)
        assert received == content[:offset] and 0 < offset < len(content)
    ws, hello, received = blocked()
    with closing(ws):
        greeting(lab, PROTOCOL, resume(hello, 0), reject=3)
        assert drain(ws, received) == offset
    ws, hello, received = blocked()
    with closing(ws):
        # A file producer can send the first part of the resumed download
        # before the ping. Check every byte regardless of ping ordering.
        response, key = reopen(lab, hello, offset)
        with closing(response):
            assert drain(ws, received) == offset
            while (chunk := response.recv()) != b"":
                assert isinstance(chunk, bytes) and len(received) < len(content)
                received.extend(chunk)
            expect_close(response, 1000, b"")
            assert received == content
        greeting(lab, PROTOCOL, resume(key, len(content)), reject=3)
    print(f"Verified both upload cancellations and resumed {len(content)} bytes at offset {offset}.")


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

        files(lab, trace)
        print(f"{Path(server).name} kept the half-closed tunnel, replayed missed bytes and rejected unsafe retries.")


def client(server):
    meter, stranded, opened = Meter(), {}, []
    with endpoint(server) as lab, socket.socket(socket.AF_UNIX) as dest, ExitStack() as active:
        lab("new", "links", "--shell=none", "--", "/bin/cat")
        source, target = str(lab.home / "source.sock"), str(lab.home / "target.sock")
        dest.bind(target)
        dest.listen()
        dest.settimeout(4)
        address = active.enter_context(delayed(lab, .04, connections=opened, meter=meter, stranded=stranded))
        proc = active.enter_context(process(SAURUS, lab, address, "-L", f"{source}:{target}"))
        wait_for(lab, proc, lambda r: len(r) == 1 and r[0]["state"] == "active")
        src, dst = pair(dest, source, active)
        original = wait_for(lab, proc, lambda r: len(r) == 1 and r[0]["connections"] == 1)
        src.shutdown(socket.SHUT_WR)
        assert dst.recv(1) == b""
        for cut, reply in [(socket.SHUT_WR, b"second"), (socket.SHUT_RDWR, b"third")]:
            old, = meter.data()[0]
            before = len(opened)
            if cut == socket.SHUT_WR:
                # The server does not see a disconnect until takeover.
                stranded[old] = threading.Event()
            old.shutdown(cut)
            wait_until("new data connection", lambda: meter.data()[0] - {old}, seconds=4)
            if old in stranded:
                assert stranded[old].wait(3), "server kept the original data connection"
            dst.sendall(reply)
            assert src.recv(len(reply), socket.MSG_WAITALL) == reply
            assert len(opened) == before + 1 and original == wait_for(lab, proc, bool)
        dst.shutdown(socket.SHUT_WR)
        assert src.recv(1) == b""
        wait_until("completed response", lambda: not meter.data()[0])

        # Without a half-close there is no safe request offset to resume.
        src, dst = pair(dest, source, active)
        before = len(opened)
        old, = meter.data()[0]
        old.shutdown(socket.SHUT_RDWR)
        disconnected(src)
        disconnected(dst)
        assert len(opened) == before
    print(f"Saurus on {Path(server).name} continued one response through two cuts and refused to retry open input.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
        client(binary)
