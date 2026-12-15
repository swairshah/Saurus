"""Exercise both CLIs on fresh loopback sockets with only our test data."""

import os
import signal
import socket
import subprocess
import sys
import time

endpoint = "unix://" + os.environ["SAURUS_SOCKET"]
clients = sys.argv[1:]
if clients[:1] == ["--test-ssh"]:
    endpoint, clients = clients[1], clients[2:]
    if not endpoint.startswith("ssh://fixture@127.0.0.1:"):
        raise ValueError("SSH test endpoint must be the loopback fixture")


def check(cli, direction):
    with socket.socket() as temp, socket.socket() as dest:
        dest.bind(("127.0.0.1", 0))
        dest.listen()
        dest.settimeout(4)
        temp.bind(("127.0.0.1", 0))
        port = temp.getsockname()[1]
        temp.close()
        proc = subprocess.Popen(
            [cli, "-S", endpoint, "--autostart=false", "forward", "new", "-s", "interop",
             direction, f"{port}:127.0.0.1:{dest.getsockname()[1]}"]
        )
        try:
            for i in range(80):
                if proc.poll() is not None:
                    raise RuntimeError(f"{cli} {direction} stopped before opening the listener")
                try:
                    source = socket.create_connection(("127.0.0.1", port), timeout=4)
                    break
                except ConnectionRefusedError:
                    time.sleep(0.04)
            else:
                raise TimeoutError(f"{direction} failed to bind")
            with source, dest.accept()[0] as receiver:
                receiver.settimeout(4)
                source.sendall(b"hello")
                if receiver.recv(5, socket.MSG_WAITALL) != b"hello":
                    raise ValueError("incorrect request")
                receiver.sendall(b"world")
                if source.recv(5, socket.MSG_WAITALL) != b"world":
                    raise ValueError("incorrect response")
        finally:
            if proc.poll() is None:
                proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


for cli in clients:
    for direction in ("-L", "-R"):
        check(cli, direction)
    print(f"{os.path.basename(cli)} passed forward and reverse loopback checks.")
