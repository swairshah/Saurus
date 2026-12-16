"""Open a second Mac client with a delayed remote and no local sessions."""
import json
from pathlib import Path
import subprocess

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def check(server):
    with endpoint(SAURUS) as local, endpoint(server) as remote, delayed(remote, .055) as address:
        shell = ("--shell=none", "--", "/bin/cat")
        remote("new", "project", *shell)
        remote("window", "new", "logs", "-s", "project", *shell)
        remote("new", "unrelated", *shell)

        def sessions():
            return {
                item["session_id"]: [tab["window_id"] for tab in json.loads(
                    remote("session", "inspect", item["session_id"], "--json"))["windows"]]
                for item in json.loads(remote("ls", "--json"))["sessions"]
            }

        before = sessions()
        project = json.loads(remote("session", "inspect", "project", "--json"))
        sid = project["session_id"]
        tab = next(wid for wid in before[sid] if wid != project["active_window_id"])
        env = dict(local.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_WINDOW_LAB=address, SAURUS_WINDOW_SESSION=sid, SAURUS_WINDOW_TAB=tab)
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopNewWindow"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=50)
        assert not result.returncode and "desktopNewWindow() passed" in result.stdout, result.stdout[-2000:]
        assert not json.loads(local("ls", "--json")).get("sessions")
        assert sessions() == before
        print(Path(server).name, "New Window restored a nondefault remote tab, independent selection, no extra sessions")


if __name__ == "__main__":
    for server in (SAURUS, REX):
        check(server)
