"""Exercise the macOS server picker with real, private Rex and Saurus servers."""

from contextlib import ExitStack
import json
import os
import plistlib
import socket
import subprocess

from check_rex_desktop import desktop, wait_for
from compare import endpoint, REX, SAURUS


def bind_home(root, saurus, rex):
    path = root / "Library/Application Support/rex/server.sock"
    path.parent.mkdir(parents=True, exist_ok=True)
    local = root / ".local/state/saurus/server.sock"
    local.parent.mkdir(parents=True, exist_ok=True)
    os.link(saurus.home / "server.sock", local)
    os.link(rex.home / "server.sock", path)


def check():
    with endpoint(SAURUS) as saurus, endpoint(REX) as rex:
        for lab, name in ((saurus, "Saurus"), (rex, "Rex")):
            lab("new", name, "--shell=none", "--", "/bin/cat")
            bind_home(lab.home, saurus, rex)

        def sessions(lab):
            return [s["session_id"] for s in json.loads(lab("ls", "--json"))["sessions"]]

        def connected(server, client):
            wait_for("desktop actions", lambda: json.loads(
                server("-C", client, "actions", "--json")).get("actions"))
            assert [sessions(saurus), sessions(rex)] == original

        original = [sessions(saurus), sessions(rex)]
        # Change only the temporary app's preference while each client is
        # alive. Reopen the same bundle without a command-line choice.
        with ExitStack() as cleanup:
            with desktop(saurus, False, local_choice="") as client:
                connected(saurus, client)
                info = saurus.home / "Saurus Lab.app/Contents/Info.plist"
                domain = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
                if not domain.startswith("local.saurus.lab."):
                    raise RuntimeError("Expected a disposable app profile")
                cleanup.callback(subprocess.run, ["/usr/bin/defaults", "delete", domain], check=True)
                subprocess.run(["/usr/bin/defaults", "write", domain, "localServerChoice",
                                "-string", "rex"], check=True)
                connected(saurus, client)
            with desktop(saurus, False, local_choice="", reuse=True, client_server=rex) as client:
                connected(rex, client)
                print("Saved Rex while connected to Saurus. Relaunch selected Rex and kept both sessions.")
                subprocess.run(["/usr/bin/defaults", "write", domain, "localServerChoice",
                                "-string", "saurus"], check=True)
                connected(rex, client)
            with desktop(saurus, False, local_choice="", reuse=True) as client:
                connected(saurus, client)
                print("Saved Saurus while connected to Rex. Relaunch returned to Saurus and kept both sessions.")

        for choice, expected in (("automatic", rex), ("rex", rex),
                                 ("saurus", saurus), ("automatic", saurus)):
            if choice == "automatic" and expected == saurus:
                path = saurus.home / "Library/Application Support/rex/server.sock"
                path.unlink()
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stale:
                    stale.bind(str(path))
                path.chmod(0o600)
            with desktop(expected, False, local_choice=choice) as client:
                connected(expected, client)
                print(choice, "→", "Rex" if expected == rex else "Saurus")
        assert [sessions(saurus), sessions(rex)] == original


if __name__ == "__main__":
    check()
