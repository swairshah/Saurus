"""Check an opt-in Saurus Server rexd process without touching any user profile."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

from compare import ROOT, SAURUS


def eventually(probe):
    end = time.monotonic() + 10
    while time.monotonic() < end:
        if value := probe():
            return value
        time.sleep(.07)
    raise AssertionError("Background plugin state did not converge")


def check(desktop):
    with tempfile.TemporaryDirectory(prefix="saurus-rexd.", dir="/tmp") as folder:
        home = Path(folder)
        socket = home / "server.sock"
        env = dict(HOME=folder, SHELL="/bin/zsh", PATH=os.environ["PATH"],
                   SAURUS_CONFIG=str(home / "init.lua"), SAURUS_SOCKET=str(socket),
                   SAURUS_HOME=str(home / "state"), XDG_CONFIG_HOME=folder)
        helper = str(Path(SAURUS).resolve())
        pidfile = home / "state/rexd/state/rexd/daemon.pid"

        def run(*args, ok=True):
            result = subprocess.run([helper, "rexd", *args], env=env, cwd=home,
                                    text=True, capture_output=True, timeout=15)
            assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
            return result.stdout if ok else result.stderr

        def status(op="status"):
            return json.loads(run("background", op, "--json"))

        @contextmanager
        def server():
            proc = subprocess.Popen([helper, "server", "run", "--restore=false"],
                                    env=env, cwd=home, stdout=subprocess.DEVNULL)
            try:
                eventually(lambda: proc.poll() is None and socket.is_socket())
                yield
            finally:
                proc.terminate()
                proc.wait(timeout=10)
                assert not pidfile.exists(), "managed daemon survived its server"

        with server():
            assert status() == dict(configured=False, enabled=False, state="off")
            assert "setup" in run("background", "on", ok=False)
            run("setup")
            assert status() == dict(configured=True, enabled=False, state="off")
            assert status("on")["enabled"]
            pid = eventually(lambda: status().get("pid"))
            assert status("on")["pid"] == pid == int(pidfile.read_text())

        with server():
            restored = eventually(lambda: status().get("pid"))
            assert restored != pid and restored == int(pidfile.read_text())
            assert status("off")["state"] == "off"
            assert not pidfile.exists()

        with server():
            assert not status()["enabled"]
            manual = subprocess.Popen([helper, "rexd", "daemon"], env=env, cwd=home)
            try:
                eventually(lambda: status()["state"] == "external")
                assert "separate" in run("background", "on", ok=False)
                assert status("off")["state"] == "external"
                assert int(pidfile.read_text()) == manual.pid and manual.poll() is None
            finally:
                manual.terminate()
                manual.wait(timeout=10)
            if desktop:
                result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopBackgroundPlugins"],
                                        cwd=ROOT, env=dict(os.environ, **env, SAURUS_REXD_BACKGROUND=helper),
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=45)
                assert not result.returncode and "desktopBackgroundPlugins() passed" in result.stdout, result.stdout[-1300:]
                assert status()["state"] == "off"
                print("The Mac settings controller started, observed and stopped the isolated background service.")
            status("on")
            eventually(lambda: status().get("pid"))
            run("teardown")
            assert not status()["enabled"] and not pidfile.exists()
        print("Background rexd survived a server restart, respected manual ownership and stopped on teardown.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--desktop", action="store_true")
    check(parser.parse_args().desktop)
