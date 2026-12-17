#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["websocket-client==1.8.0"]
# ///
"""Send binary data through placed file and tunnel panes on private Unix sockets."""
from base64 import urlsafe_b64decode
from contextlib import closing
from io import BytesIO
from pathlib import Path
import socket
import tarfile
import time
import uuid

from check_events import Trace
from check_service_blocks import spec
from check_terminal_stream import expect_close, greeting
from compare import REX, SAURUS, endpoint
from reverse import bridge


PROTOCOL = "rex.data.bytes.v1"


def stream(lab, ticket):
    ws, hello = greeting(lab, PROTOCOL, b"\x01" + urlsafe_b64decode(ticket + "=="))
    assert any(hello[24:]) and hello[17:20] == bytes(3)
    return ws, hello[1:17]


def interrupt(ws):
    ws.sock.shutdown(socket.SHUT_RDWR)
    ws.sock.close()


def check(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, wait):
        t = Trace(lab, send, wait, ("/bin/cat",))
        t.events()
        t.connect()

        def placed(kind):
            bid, = t.call("new_window", layout=dict(block=spec(lab.home, kind)))["block_ids"]
            return bid

        def ended(key, pos):
            # Allow the data handler to observe EOF before claiming the stream.
            time.sleep(.12)
            greeting(lab, PROTOCOL, b"\x02" + key + pos.to_bytes(8, "little"), reject=3)

        fs = placed("fs.fs")
        data = bytes(range(256)) * 513
        name = "source π.bin"
        (lab.home / name).write_bytes(data)

        def transfer(method, **args):
            args["ref"] = method + ":" + str(uuid.uuid4())
            request = t.call("block.method", block_id=fs, method=method + "_begin", args=args)
            return stream(lab, request["ticket"])

        ws, first = transfer("download", paths=[name])
        with closing(ws):
            archive = bytearray()
            while (chunk := ws.recv()) != b"":
                assert isinstance(chunk, bytes) and len(archive) < len(data) + 32768
                archive.extend(chunk)
            expect_close(ws, 1000, b"")
        archive = bytes(archive)
        with tarfile.open(fileobj=BytesIO(archive)) as tf:
            assert tf.getnames() == [name]
            assert tf.extractfile(name).read() == data
        ended(first, len(archive))

        dest = lab.home / "copy.bin"
        options = dict(entries=1, roots=1, size=len(data), path=str(dest))
        ws, second = transfer("upload", **options)
        with closing(ws):
            # The file provider ends its output before receiving the archive.
            # Only the final close confirms the destination was committed.
            assert ws.recv() == b""
            for i in range(0, len(archive), 8192):
                ws.send_binary(archive[i:i + 8192])
            ws.send_binary(b"")
            expect_close(ws, 1000, b"")
        assert dest.read_bytes() == data
        ended(second, 0)

        dest.write_bytes(b"preserve this file")
        ws, third = transfer("upload", **options)
        ws.send_binary(archive[:4096])
        interrupt(ws)
        ended(third, 0)
        assert dest.read_bytes() == b"preserve this file"

        with socket.socket(socket.AF_UNIX) as receiver:
            receiver.bind(spec(lab.home, "tunnel.dial")["options"]["path"])
            receiver.listen()
            receiver.settimeout(4)
            tunnel = placed("tunnel.dial")
            ticket = t.call("data.connect", block_id=tunnel, data_ref_id="conn:" + str(uuid.uuid4()),
                            subprotocol=PROTOCOL)["ticket"]
            ws, fourth = stream(lab, ticket)
            with receiver.accept()[0] as sock:
                sock.settimeout(4)
                ws.send_binary(data[:4096])
                assert sock.recv(4096, socket.MSG_WAITALL) == data[:4096]
                sock.sendall(data[:12])
                assert ws.recv() == data[:12]
                interrupt(ws)
                assert sock.recv(1) == b""
            ended(fourth, 12)
        assert len({first, second, third, fourth}) == 4
        greeting(lab, PROTOCOL, b"\x02" + bytes(24), reject=1)
        print(f"{Path(server).name} matched file bytes, interruption safety and duplex tunnel closure.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
