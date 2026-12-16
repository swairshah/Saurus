"""Check native floating pane commands and verify process continuity externally."""

import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, ROOT, SAURUS
from reverse import bridge


def check(server):
    with endpoint(server) as lab:
        lab("new", "float", "--shell=none", "--", "/bin/cat")
        lab("window", "new", "destination", "-s", "float", "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]

        def view():
            return json.loads(lab("session", "inspect", sid, "--json"))

        first, second = view()["windows"]
        bid = first["focused_block_id"]
        lab("split", "-b", bid, "--shell=none", "--", "/bin/cat")
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (api, _):
            api("session.attach", session_id=sid)
            api("session.float_block", session_id=sid, block_id=bid, bounds=[0.2, 0.15, 0.45, 0.5])
            api("session.focus_block", session_id=sid, block_id=bid)

        def pid():
            return json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]

        original = pid()
        lab("send", "-b", bid, "--submit", "still-here")
        env = dict(lab.env, SAURUS_FLOAT_LAB="1", SAURUS_FLOAT_BLOCK=bid,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_FLOAT_ADDRESS=lab.address)
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopFloatingMoves"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=50,
        )
        assert run.returncode == 0 and "desktopFloatingMoves() passed" in run.stdout, run.stdout[-1800:]
        current = view()
        assert len(current["windows"]) == 3
        blocks = [b for w in current["windows"] for l in w["layers"] for b in l.get("blocks", [])]
        assert len(blocks) == 3
        assert all(b["creator_name"] == "com.superlogical.terminal" for b in blocks)
        active = next(w for w in current["windows"] if w["window_id"] == current["active_window_id"])
        assert active["window_id"] not in (first["window_id"], second["window_id"])
        floating = next(l for l in active["layers"] if l["kind"] == "floating")
        assert floating["blocks"][0]["block_id"] == bid
        assert [round(v, 3) for v in floating["bounds"]] == [0.4, 0.15, 0.45, 0.5]
        assert pid() == original and "still-here" in lab("capture", "-b", bid, "--trim")
        print(f"{Path(server).name} moved a floating pane twice with its PID, output and bounds intact.")


if __name__ == "__main__":
    for server in (SAURUS, REX):
        check(server)
