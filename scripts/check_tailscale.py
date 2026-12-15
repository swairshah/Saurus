#!/usr/bin/env python3
"""Cross-test both CLIs with isolated servers. Never enroll a device."""

import json
import subprocess
from pathlib import Path

from compare import REX, SAURUS, ROOT, endpoint


def compare_disabled():
    disabled = {"allow_tailnet_members": False, "state": "disabled"}
    for server in (REX, SAURUS):
        with endpoint(server) as lab:
            for client in (REX, SAURUS):

                def run(*cmd, succeeds=True):
                    p = subprocess.run(
                        [
                            client,
                            "-S",
                            lab.address,
                            "--autostart=false",
                            "server",
                            "tailscale",
                            *cmd,
                            "--json",
                        ],
                        env=lab.env,
                        cwd=lab.home,
                        capture_output=True,
                        text=True,
                        timeout=6,
                    )
                    assert p.returncode == (0 if succeeds else 1), (cmd, p)
                    return p.stdout if succeeds else p.stderr

                for action in ("off", "logout"):
                    assert json.loads(run(action)) == disabled
                for args in (("login",), ("rename", "example")):
                    failure = run(*args, succeeds=False)
                    assert "enable Tailscale before" in failure
                    if client == REX:
                        assert "status=409 code=conflict" in failure
                assert "tailscale is off" in run("pair", succeeds=False)
                status = json.loads(lab("api", "call", "server.status", "{}"))
                assert status["tailscale"] == disabled
                assert all(row["transport"] == "unix" for row in status["listeners"])
    print(
        "Both CLIs and servers matched on disabled Tailscale, logout, login, rename and pair."
    )


if __name__ == "__main__":
    import os

    compare_disabled()
    env = dict(
        os.environ,
        SAURUS_CLI=str(Path(SAURUS).resolve()),
        SAURUS_REFERENCE_CLI=str(Path(REX).resolve()),
    )
    subprocess.run(
        [
            "go",
            "test",
            "-tags",
            "ghostty,saurus_cli_comparison",
            "-count=1",
            "-run",
            "^TestTailPairCLI$",
            ".",
        ],
        cwd=ROOT / "server",
        env=env,
        check=True,
        timeout=120,
    )
    print("The two CLIs returned the same HTTPS address and terminal QR cells.")
