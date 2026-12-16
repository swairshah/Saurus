"""Exercise a remote open, simulated browser and loopback callback on one Mac."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

from compare import REX, ROOT, SAURUS, endpoint


def check(server):
    with endpoint(server) as lab, socket.socket() as backend:
        lab("new", "login", "--shell=none", "--", "/bin/cat")
        backend.bind(("127.0.0.1", 0))
        backend.listen()
        backend.settimeout(4)
        occupied = backend.getsockname()[1]
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]

        # The two machines share a loopback interface in this test. Translate
        # only the final dial target, keeping the original browser listener.
        helper = lab.home / "helper"
        helper.write_text(f"""#!{sys.executable}
import os, sys
args = sys.argv[1:]
if '--sign-in' in args:
    assert 'private' not in str(args)
    assert args[-1] == 'localhost:' + args[args.index('--port') + 1]
    assert args[-1] in ['localhost:{port}', 'localhost:{occupied}']
    args[-1] = 'localhost:{occupied}'
os.execv({SAURUS!r}, [{SAURUS!r}, *args])
""")
        helper.chmod(0o700)
        ready = lab.home / "ready"
        env = dict(lab.env, SAURUS_SIGNIN_LAB=lab.address, SAURUS_SIGNIN_PORT=str(port),
                   SAURUS_SIGNIN_READY=str(ready), SAURUS_TEST_HELPER=str(helper))
        with subprocess.Popen(["swift", "test", "--skip-build", "--filter", "desktopSignIn"],
                              cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as app:
            try:
                for _ in range(400):
                    if ready.exists() or app.poll() is not None:
                        break
                    time.sleep(.05)
                assert ready.exists(), "desktop did not attach"
                page = ready.read_text()
                try:
                    lab("open", page.replace(str(port), str(occupied)))
                    raise AssertionError("The occupied callback port was accepted")
                except ValueError as failure:
                    assert "not opened" in str(failure), failure
                lab("open", page)

                # A speculative connection must not start the shutdown timer.
                with socket.create_connection(("127.0.0.1", port), timeout=4):
                    pass
                time.sleep(5.5)
                with socket.create_connection(("::1", port), timeout=4) as browser:
                    request = b"GET /callback?code=synthetic HTTP/1.0\r\n\r\n"
                    reply = b"HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                    browser.sendall(request)
                    for _ in range(2):
                        with backend.accept()[0] as remote:
                            remote.settimeout(4)
                            data = remote.recv(len(request), socket.MSG_WAITALL)
                            if not data:
                                continue
                            assert data == request
                            remote.sendall(reply)
                            assert browser.recv(len(reply), socket.MSG_WAITALL) == reply
                            break
                    else:
                        raise AssertionError("No callback received")
                output = app.communicate(timeout=12)[0]
                assert app.returncode == 0 and "desktopSignIn() passed" in output, output[-1300:]
                assert not json.loads(lab("forward", "ls", "-A", "--json")).get("forwards")
                print(f"{Path(server).name} rejected a busy port, survived an empty preconnect, "
                      "relayed a callback and released the forward.")
            except BaseException:
                if app.poll() is None:
                    app.terminate()
                print(app.communicate(timeout=5)[0][-1300:])
                raise


if __name__ == "__main__":
    for executable in (SAURUS, REX):
        check(executable)
