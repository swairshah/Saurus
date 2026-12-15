"""Check Mac reload requests using two disposable profiles."""

import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, ROOT, SAURUS


def exercise(server):
    with endpoint(SAURUS) as local, endpoint(server) as remote:
        for lab in (local, remote):
            lab("new", "desk", "--shell=none", "--", "/bin/cat")

        def pids():
            result = []
            for lab in (local, remote):
                (block,) = json.loads(lab("block", "ls", "--json"))["blocks"]
                result.append(
                    json.loads(
                        lab("block", "call", "process", "-b", block["block_id"])
                    )["child"]["pid"]
                )
            return result

        before = pids()
        local(
            "api",
            "call",
            "hosts.put",
            json.dumps({"host": {"label": "Studio", "endpoints": [remote.address]}}),
        )
        env = dict(
            local.env,
            SAURUS_CONFIG_LAB="1",
            SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
            SAURUS_TEST_REMOTE_CONFIG=str(remote.home / "init.lua"),
        )
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopConfigurationReload"],
            env=env,
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=50,
        )
        assert (
            run.returncode == 0 and "desktopConfigurationReload() passed" in run.stdout
        ), run.stdout[-1600:]
        assert before == pids()
        print(
            "Mac configuration reload with",
            Path(server).name,
            "preserved both PTYs and showed errors, warnings and recovery.",
        )


if __name__ == "__main__":
    for server in (SAURUS, REX):
        exercise(server)
