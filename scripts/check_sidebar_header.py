"""Click the desktop toolbar with a mounted terminal on a disposable socket."""

import json
from pathlib import Path
import subprocess

from compare import endpoint, ROOT, REX, SAURUS


def check(server):
    with endpoint(server) as lab:
        lab("new", "toolbar", "--shell=none", "--", "/bin/cat")
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_HEADER_LAB=lab.address)
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopSidebarHeader"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40,
        )
        assert run.returncode == 0 and "desktopSidebarHeader() passed" in run.stdout, run.stdout[-2400:]
        state = json.loads(lab("session", "inspect", "toolbar", "--json"))
        assert len(state["windows"]) == 4
        print(f"{Path(server).name}: Activity, Command Palette and New Tab worked while shrinking and expanding.")


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        check(binary)
