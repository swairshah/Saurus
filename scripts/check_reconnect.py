"""Drop a real Mac helper twice, then undo a close on the original PTY."""
from contextlib import ExitStack
import json
from pathlib import Path
import subprocess
import time

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def run(lab, env, outage):
    with ExitStack() as link:
        if outage:
            env["SAURUS_RECOVERY_ADDRESS"] = link.enter_context(delayed(lab, .006))
            env["SAURUS_RECOVERY_MARKER"] = str(lab.home / "cut-")
        proc = subprocess.Popen(
            ["swift", "test", "--skip-build", "--filter", "desktopConnectionRecovery"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            for i in range(2 if outage else 0):
                marker = lab.home / f"cut-{i}"
                deadline = time.monotonic() + 20
                while not marker.exists() and proc.poll() is None and time.monotonic() < deadline:
                    time.sleep(.025)
                if not marker.exists():
                    break
                link.close()
                (lab.home / "delayed.sock").unlink()
                if i == 0:
                    time.sleep(1.4)
                address = link.enter_context(delayed(lab, .006))
                assert address == env["SAURUS_RECOVERY_ADDRESS"]
            output, _ = proc.communicate(timeout=35)
            assert not proc.returncode and "desktopConnectionRecovery() passed" in output, output[-1700:]
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()


def check(server, outage):
    with endpoint(server) as lab:
        lab("new", "recovery", "--shell=none", "--", "/bin/cat")
        lab("window", "new", "other", "-s", "recovery", "--shell=none", "--", "/bin/cat")
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]

        def pid():
            return json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]

        before = pid()
        env = dict(lab.env, SAURUS_RECOVERY_ADDRESS=lab.address,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        run(lab, env, outage)
        assert pid() == before
        for _ in range(50):
            screen = json.loads(lab("block", "call", "format", "-b", bid))["content"]
            if "after-loss" in screen:
                break
            time.sleep(.04)
        assert "after-loss" in screen
        mode = "automatic retry after socket loss" if outage else "helper replacement"
        print(f"Mac on {Path(server).name} ({mode}) recovered twice, reopened the same pane and PID, "
              "received new input and started a fresh client after explicit disconnect.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server, True)
        check(server, False)
