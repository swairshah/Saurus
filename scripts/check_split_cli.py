"""Check the resulting pane layout for split commands on private Unix sockets."""

import json
import math
from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint


def check(server):
    with endpoint(server) as lab:
        for cli in (REX, SAURUS):
            for direction in ("", "left", "right", "above", "below"):
                for focus in (False, True):
                    created = json.loads(lab("new", "test", "--json", "--shell=none", "--", "/bin/cat"))
                    sid = created["session_id"]
                    first = created["initial_windows"][0]["block_ids"][0]
                    flags = ["--split", direction] if direction else []
                    command = [
                        cli, "-S", lab.address, "--autostart=false", "split", "-b", first,
                        *flags, "--ratio", "35", "--focus=" + str(focus).lower(),
                        "--shell=none", "--json", "--", "/bin/cat",
                    ]
                    reply = json.loads(subprocess.check_output(command, env=lab.env, cwd=lab.home, timeout=6))
                    new = reply["block_ids"][0]
                    window = json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]
                    root = window["layers"][0]["layout"]["split"]
                    before = direction in ("left", "above")
                    actual = [root[s]["block_id"] for s in ("before", "after")]
                    assert actual == ([new, first] if before else [first, new]), (command, root)
                    assert root["direction"] == ("vertical" if direction in ("above", "below") else "horizontal")
                    assert math.isclose(root["ratio"], .35 if before else .65), (command, root)
                    assert window["focused_block_id"] == (new if focus else first), command
                    lab("kill", sid)
            print(Path(cli).name, "on", Path(server).name, "matched all 10 placements, ratios and focus choices.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
