"""Compare pane selection on disposable Rex and Saurus servers."""
import json
import random

from compare import REX, SAURUS, endpoint
from reverse import bridge


def navigation(server, seed, *, extra=0):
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
        return targets


def check():
    # Equal distances exercise ties. The uneven layouts also cover wraps
    # that don't lead back through the same sequence of panes.
    rng = [random.Random(837), random.Random(837)]
    count = 0
    for trial in range(13):
        rex, saurus = [navigation(server, seed if trial else None, extra=3 if trial > 1 else 0)
                       for seed, server in zip(rng, (REX, SAURUS))]
        for key, expected in rex.items():
            assert saurus[key] == expected, (trial, key, expected, saurus[key])
        count += len(rex)
    print(f"Rex and Saurus agreed on {count} pane moves across 13 layouts, with and without wrap.")


if __name__ == "__main__":
    check()
