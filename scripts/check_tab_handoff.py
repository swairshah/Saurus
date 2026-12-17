"""Compare explicit tab selections while another client owns the shell grids."""
from contextlib import ExitStack
import json
from pathlib import Path
import time

from check_cold_input import job
from check_remote_latency import delayed
from check_reopen_input import tab
from check_rex_desktop import desktop, wait_for
from check_session_traffic import metered_profile
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server, reference, remote=False):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        local = lab
        if remote:
            address = stack.enter_context(delayed(lab, .120))
            local = metered_profile(stack, lab, False, address)

        def connection(host):
            call, _ = stack.enter_context(bridge(
                [SAURUS, "-S", host.address, "--autostart=false"], host.env, raw=True))
            return call

        peer = connection(lab)
        first, shell, solo_log = job(lab, "Shell")
        second, left, left_log = job(lab, "Split")
        _, right, right_log = job(lab, "Right", split=left)
        split = json.loads(lab("session", "inspect", second, "--json"))["windows"][0]["window_id"]
        single, last, tab_log = tab(lab, second, "Last")
        paths = {shell: solo_log, left: left_log, right: right_log, last: tab_log}
        sessions = {shell: first, left: second, right: second, last: second}
        peer_id = peer("session.attach", session_id=first)["client_id"]
        peer("session.attach", session_id=second)
        other = dict(columns=141, rows=43, cell_width_px=7, cell_height_px=14)
        for bid, sid in sessions.items():
            peer("block.method", session_id=sid, block_id=bid, method="resize", args=other)

        def reclaim():
            for sid in (first, second):
                peer("session.own_block", session_id=sid, mode="take",
                     block_ids=[bid for bid in paths if sessions[bid] == sid])

        def size(bid):
            return peer("block.method", session_id=sessions[bid], block_id=bid, method="size", args={})

        reclaim()
        client = stack.enter_context(desktop(local, reference, fresh=reference, test_actions=reference))
        send = connection(local)

        def perform(name, **args):
            send("client.perform", client_id=client, action=name, args=args)

        def membership(*sessions):
            def listed():
                for row in peer("client.list", kinds=["app"])["clients"]:
                    if set(row.get("session_ids") or []) == set(sessions):
                        return row["client_id"]

            viewer = wait_for("desktop session membership", listed)
            inspected = peer("client.inspect", client_id=viewer)["client"]
            assert set(inspected["session_ids"]) == set(sessions)
            scoped = peer("session.list_clients", session_id=first)["clients"]
            assert "session_ids" not in next(r for r in scoped if r["client_id"] == viewer)
            return viewer

        viewer = membership(first, second)
        if not remote:
            assert viewer == client
            wait_for("first measured terminal", lambda: any(
                len(size(b).get("desired", [])) > 1 for b in paths))
        time.sleep(.45)
        assert all(size(b).get("owner") == peer_id for b in paths), "startup took an existing grid"

        # The initially displayed session depends on the server. Start on
        # Shell, then force a real tab change for each measured selection.
        perform("session.select", session_id=first)
        time.sleep(.45)
        typed = {bid: [] for bid in paths}

        def visit(key, target, visible, action, **args):
            reclaim()
            perform(action, **args)
            if not reference:
                # Test the very next event, before polling for any resize.
                perform("pane.send_key", key=key)

            def ready():
                return all(size(b).get("owner") not in (None, peer_id) for b in visible)

            wait_for(f"selected grids for {key}", ready)
            if reference:
                perform("pane.send_key", key=key)
            for bid in paths:
                grid = size(bid)
                if bid not in visible:
                    assert grid["owner"] == peer_id and all(grid[k] == v for k, v in other.items()), grid
                    continue
                owner = grid["owner"]
                assert owner == viewer
                requested = next(o for o in grid["desired"] if o["client_id"] == owner)
                assert all(grid[k] == requested[k] for k in ("columns", "rows")), grid
                assert grid["cell_width_px"] > 0 and grid["cell_height_px"] > 0
                if bid == target:
                    typed[bid].append(f'{grid["columns"]} {grid["rows"]} {key}')
            wait_for(f"PTY key {key}", lambda: len(paths[target].read_text().splitlines()) >= len(typed[target]))
            for bid, log in paths.items():
                actual = [line.split(" ", 1)[1] for line in log.read_text().splitlines()]
                assert actual == typed[bid], (key, log.name, actual, typed[bid])
            time.sleep(.2)

        visit("a", last, [last], "session.select", session_id=second, window_id=single)
        visit("b", right, [left, right], "session.select", session_id=second, window_id=split)
        reclaim()
        perform("session.select", session_id=second, window_id=split)
        time.sleep(.35)
        assert all(size(b)["owner"] == peer_id for b in paths), "same tab took another viewer's shell"
        visit("c", shell, [shell], "session.select", session_id=first)
        visit("d", right, [left, right], "session.select", session_id=second, window_id=split)
        for forward, back in [("e", "f"), ("g", "h"), ("i", "j")]:
            visit(forward, last, [last], "client.tab.next")
            visit(back, right, [left, right], "client.tab.previous")
        third, _, _ = job(lab, "Third")
        assert membership(first, second, third) == viewer
        lab("kill", third)
        assert membership(first, second) == viewer
        print("Rex" if reference else "Saurus", "on", Path(server).name,
              "at 120 ms RTT" if remote else "locally", "passed", list(typed.values()), flush=True)


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server, True)
        check(server, False)
        check(server, False, remote=True)
