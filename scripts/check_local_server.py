"""Exercise the macOS server picker with real, private Rex and Saurus servers."""

import json
import os
import socket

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

        original = [sessions(saurus), sessions(rex)]
        for choice, expected in (("", saurus), ("automatic", rex), ("rex", rex),
                                 ("saurus", saurus), ("automatic", saurus)):
            if choice == "automatic" and expected == saurus:
                path = saurus.home / "Library/Application Support/rex/server.sock"
                path.unlink()
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stale:
                    stale.bind(str(path))
                path.chmod(0o600)
            with desktop(expected, False, local_choice=choice) as client:
                wait_for("desktop actions", lambda: json.loads(
                    expected("-C", client, "actions", "--json")).get("actions"))
                assert [sessions(saurus), sessions(rex)] == original
                print(choice or "default", "→", "Rex" if expected == rex else "Saurus")
        assert [sessions(saurus), sessions(rex)] == original


if __name__ == "__main__":
    check()
