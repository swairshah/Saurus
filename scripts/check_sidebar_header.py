"""Click the desktop toolbar with a mounted terminal on a disposable socket."""

import json
from pathlib import Path
import subprocess

from compare import endpoint, ROOT, REX, SAURUS


def check(server):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text('''
rex.bind("cmd+p>e", "client.tab.new")
rex.bind("cmd+p>h", "client.key_hints.show")
rex.bind("palette/g>j", "client.list.next")
''')
        lab("config", "reload")
        lab("new", "toolbar", "--shell=none", "--", "/bin/cat")
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_HEADER_LAB=lab.address)
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopSidebarHeader"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40,
        )
        assert run.returncode == 0 and "desktopSidebarHeader() passed" in run.stdout, run.stdout[-2400:]
        state = json.loads(lab("session", "inspect", "toolbar", "--json"))
        assert len(state["windows"]) == 4
        print(f"{Path(server).name}: Sidebar controls, outside clicks and shortcut hints passed in the mounted window.")


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        check(binary)
