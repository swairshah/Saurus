"""Exercise the macOS server picker with real, private Rex and Saurus servers."""

from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess

from check_rex_desktop import desktop, output, wait_for
from compare import endpoint, REX, ROOT, SAURUS


def bind_home(root, saurus, rex):
    path = root / "Library/Application Support/rex/server.sock"
    path.parent.mkdir(parents=True, exist_ok=True)
    local = root / ".local/state/saurus/server.sock"
    local.parent.mkdir(parents=True, exist_ok=True)
    os.link(saurus.home / "server.sock", local)
    os.link(rex.home / "server.sock", path)


@contextmanager
def relaunch(root, domain, server):
    """Run the same relaunch helper as Settings, with the new window hidden."""
    import AppKit

    app = (root / "Saurus Lab.app").resolve()
    assert domain.startswith("local.saurus.lab.")

    def instances():
        running = AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(domain)
        return [item for item in running if Path(item.bundleURL().path()).resolve() == app]

    def connected():
        pids = {item.processIdentifier() for item in instances() if item.isHidden()}
        for row in json.loads(server("client", "ls", "--json")).get("clients") or []:
            if (row.get("info") or {}).get("kind") != "app" or row["connection_state"] != "connected":
                continue
            if int(output("ps", "-p", str(row["principal"]["pid"]), "-o", "ppid=")) in pids:
                return row["client_id"]

    assert not instances()
    try:
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "scheduleLocalServerRelaunch"],
            cwd=ROOT, env=dict(os.environ, SAURUS_RELAUNCH_LAB=str(root)),
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=40)
        assert not run.returncode and "scheduleLocalServerRelaunch() passed" in run.stdout, run.stdout[-1800:]
        yield wait_for("relaunch after the old process exited", connected, 15)
        assert len(instances()) == 1
    finally:
        for item in instances():
            item.terminate()
        wait_for("lab app did not exit", lambda: not instances())


def check():
    with endpoint(SAURUS) as saurus, endpoint(REX) as rex:
        blocks = {}
        for lab, name in ((saurus, "Saurus"), (rex, "Rex")):
            result = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/cat"))
            blocks[lab] = result["initial_windows"][0]["block_ids"][0]
            bind_home(lab.home, saurus, rex)

        def sessions():
            state = []
            for lab, block in blocks.items():
                ids = [s["session_id"] for s in json.loads(lab("ls", "--json"))["sessions"]]
                pid = json.loads(lab("block", "call", "process", "-b", block))["child"]["pid"]
                assert pid > 0
                state.append((ids, pid))
            return state

        def connected(server, client):
            wait_for("desktop actions", lambda: json.loads(
                server("-C", client, "actions", "--json")).get("actions"))
            assert sessions() == original

        original = sessions()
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
                subprocess.run(["/usr/bin/defaults", "write", domain, "didOpenWorkspace",
                                "-bool", "YES"], check=True)
                subprocess.run(["/usr/bin/defaults", "write", domain, "localServerChoice",
                                "-string", "rex"], check=True)
                connected(saurus, client)
            with relaunch(saurus.home, domain, rex) as client:
                connected(rex, client)
                print("Saved Rex while connected to Saurus. Relaunch selected Rex and kept both sessions.")
                subprocess.run(["/usr/bin/defaults", "write", domain, "localServerChoice",
                                "-string", "saurus"], check=True)
                connected(rex, client)
            with relaunch(saurus.home, domain, saurus) as client:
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
        assert sessions() == original
        print("Both session IDs and both running process IDs survived every launch.")


if __name__ == "__main__":
    check()
