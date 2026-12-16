"""Drop a real Mac helper twice, then undo a close on the original PTY."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess
import time

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def run(lab, env, outage, offline_seconds):
    with ExitStack() as stack, ExitStack() as link:
        if outage:
            local = stack.enter_context(endpoint(SAURUS))
            local("new", "desktop", "--shell=none", "--", "/bin/cat")
            address = link.enter_context(delayed(lab, .006))
            local("api", "call", "hosts.put", json.dumps({"host": {"label": "Lab", "endpoints": [address]}}))
            env = dict(local.env, SAURUS_RECOVERY_ADDRESS=address,
                       SAURUS_TEST_HELPER=env["SAURUS_TEST_HELPER"])
            env["SAURUS_RECOVERY_MARKER"] = str(lab.home / "cut-")
        proc = subprocess.Popen(
            ["swift", "test", "--skip-build", "--filter", "desktopConnectionRecovery"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            for i in range(2 if outage else 0):
                marker = lab.home / f"cut-{i}"
                deadline = time.monotonic() + 35
                while not marker.exists() and proc.poll() is None and time.monotonic() < deadline:
                    time.sleep(.025)
                if not marker.exists():
                    break
                link.close()
                (lab.home / "delayed.sock").unlink()
                if i == 0:
                    time.sleep(offline_seconds)
                address = link.enter_context(delayed(lab, .006))
                assert address == env["SAURUS_RECOVERY_ADDRESS"]
            output, _ = proc.communicate(timeout=35)
            assert not proc.returncode and "desktopConnectionRecovery() passed" in output, output[-1700:]
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
        # Let the proxy flush the closing frames before taking the link down.
        for _ in range(50):
            rows = json.loads(lab("api", "call", "client.list", "{}")).get("clients", [])
            clients = [row for row in rows if row["info"]["kind"] == "app"]
            if not clients:
                break
            time.sleep(.04)
        assert not clients, [(c["client_id"], c["connection_state"]) for c in clients]


def exercise(lab, address, server, *, context=None, outage=False):
    sid = json.loads(lab("new", "recovery", "--json", "--shell=none", "--", "/bin/cat"))["session_id"]
    lab("window", "new", "other", "-s", "recovery", "--shell=none", "--", "/bin/cat")
    bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]

    def pid():
        return json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]

    before = pid()
    env = dict(lab.env, **(context or {}))
    env.update(SAURUS_RECOVERY_ADDRESS=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
    if context:
        env["PATH"] += ":" + os.environ["PATH"]
    # Eleven seconds exceeds the four initial retries at 1, 3, 6 and 10s.
    run(lab, env, outage, 11 if server == SAURUS else 1.4)
    assert pid() == before
    for _ in range(50):
        screen = json.loads(lab("block", "call", "format", "-b", bid))["content"]
        if "after-loss" in screen:
            break
        time.sleep(.04)
    assert "after-loss" in screen
    mode = "automatic retry after socket loss" if outage else "helper replacement"
    lab("kill", sid)
    print(f"Mac on {Path(server).name} ({mode}) recovered twice, reopened the same pane and PID, "
          "received new input and started a fresh client after explicit disconnect.")


def check(server, outage):
    with endpoint(server) as lab:
        exercise(lab, lab.address, server, outage=outage)


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server, True)
        check(server, False)
