"""Compare pane selection on disposable Rex and Saurus servers."""
import argparse
import json
import os
from pathlib import Path
import random
import subprocess
from tempfile import TemporaryDirectory

from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge


def navigation(server, seed, *, extra=0, fixtures=None):
    # Build each tree twice with the same split order. Compare positions in
    # the tree, since servers assign unrelated block IDs on each server.
    shell = ("--json", "--shell=none", "--", "/bin/cat")
    with endpoint(server) as lab, bridge(
            [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (api, _):
        info = json.loads(lab("new", "navigation", *shell))
        sid = info["session_id"]
        first = info["initial_windows"][0]["block_ids"][0]

        def split(anchor, direction, ratio):
            created = json.loads(lab("split", "-b", anchor, "--split", direction, "--ratio", str(ratio), *shell))
            return created["block_ids"][0]

        def ratio():
            return seed.randrange(13, 89) if seed else 50

        second = split(first, "right", ratio())
        third = split(first, "below", ratio())
        fourth = split(second, "below", ratio())
        fifth = split(third, "right", ratio())
        ids = [first, second, third, fourth, fifth]
        for _ in range(extra):
            ids.append(split(seed.choice(ids), seed.choice(["right", "left", "below", "above"]),
                             seed.randrange(20, 80)))
        api("session.attach", session_id=sid)
        targets = {}
        for index, bid in enumerate(ids):
            for action in ("left", "up", "right", "down", "next", "previous"):
                for wrap in (False, True):
                    api("session.focus_block", session_id=sid, block_id=bid)
                    if action in ("next", "previous"):
                        api(f"session.focus_{action}_pane", session_id=sid, wrap=wrap)
                    else:
                        api("session.focus_direction", session_id=sid, direction=action, wrap=wrap)
                    window = api("session.view", session_id=sid)["windows"][0]
                    targets[index, action, wrap] = ids.index(window["focused_block_id"])
        if fixtures is not None:
            with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (send, until):
                send("saurus.subscribe")
                tab = until(lambda m: m["type"] == "state")["state"]["sessions"][0]["windows"][0]
                moves = [{"direction": action, "wrap": wrap, "to": ids[target], "from": ids[index]}
                         for (index, action, wrap), target in targets.items()]
                fixtures.append(dict(tab=tab, moves=moves))
        return targets


def check(mac=False):
    # Equal distances exercise ties. The uneven layouts also cover wraps
    # that don't lead back through the same sequence of panes.
    rng = [random.Random(837), random.Random(837)]
    fixtures = [] if mac else None
    count = 0
    for trial in range(13):
        rex, saurus = [navigation(server, seed if trial else None, extra=3 if trial > 1 else 0, fixtures=fixtures)
                       for seed, server in zip(rng, (REX, SAURUS))]
        for key, expected in rex.items():
            assert saurus[key] == expected, (trial, key, expected, saurus[key])
        count += len(rex)
    print(f"Rex and Saurus agreed on {count} pane moves across 13 layouts, with and without wrap.")
    if mac:
        with TemporaryDirectory() as folder:
            path = Path(folder) / "pane-moves.json"
            path.write_text(json.dumps(fixtures))
            run = subprocess.run(["swift", "test", "--skip-build", "--filter", "comparePaneMoves"],
                                 cwd=ROOT, timeout=45, env=dict(os.environ, SAURUS_PANE_MOVES=str(path)),
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            assert run.returncode == 0 and "comparePaneMoves() passed" in run.stdout, run.stdout[-1800:]
            print(f"The Mac resolved all {2 * count} moves from the two sets of live layouts.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac", action="store_true", help="also check the Mac after building the Swift tests")
    check(parser.parse_args().mac)
