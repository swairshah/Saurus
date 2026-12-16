"""Compare control and terminal dimensions across three attached desktops."""
from pathlib import Path

from check_events import LEAF, Trace, owner
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server, scenario):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, until):
        t = Trace(lab, send, until, ("/bin/cat",))
        with t.viewer() as second, t.viewer() as third:
            viewers = [send, second, third]
            ids = [t.connect(viewer) for viewer in viewers]
            grids = [dict(columns=90+i, rows=30+i, cell_width_px=8+i, cell_height_px=16+i)
                     for i in range(3)]
            pane = dict(block_id=t.bid)

            def claim(index, mode):
                name = "disown_block" if mode == "release" else "own_block"
                args = {} if mode == "release" else {"mode": mode}
                t.call(name, viewer=viewers[index], block_ids=[t.bid], **args)

            def grid(who, *, last=None, desired=(0, 1, 2)):
                size = t.call("block.method", method="size", args={}, **pane)
                assert size.get("owner") == (ids[who] if who is not None else None), size
                expected = grids[last if last is not None else who]
                assert all(size.get(k) == v for k, v in expected.items()), (size, expected)
                assert sorted(x["client_id"] for x in size.get("desired") or []) == sorted(
                    ids[i] for i in desired), size

            for i, viewer in enumerate(viewers):
                claim(i, "request")
                t.call("block.method", viewer=viewer, method="resize", args=grids[i], **pane)
            grid(0)
            t.expect(owner(t.bid, "request", owner=ids[0]), t.view())

            if scenario == "handoff":
                claim(0, "release")
                grid(2)
                claim(2, "release")
                grid(1)
                # A renewed request moves a waiting desktop ahead of the others.
                claim(0, "request")
                claim(2, "request")
                claim(0, "request")
                claim(1, "release")
                grid(0)
                # A takeover outranks passive viewers, even after further requests.
                claim(1, "take")
                claim(2, "request")
                claim(0, "take")
                claim(1, "request")
                claim(2, "request")
                t.call("detach")
                t.call("attach")
                grid(1, desired=(1, 2))
                claim(1, "release")
                grid(2, desired=(1, 2))
                claim(2, "release")
                grid(None, last=2, desired=(1, 2))
            else:
                operation = scenario
                restored = [t.bid]
                if scenario in ("split", "split window"):
                    extra = t.call("new_split", anchor_id=t.bid, direction="horizontal",
                                   side="after", layout=LEAF, focus=True)["block_ids"][0]
                    t.events()
                    operation = "block.close" if scenario == "split" else "close_window"
                    if scenario == "split window":
                        restored.append(extra)
                params = {"destroy": {}, "close_window": {"window_id": t.wid}, "block.close": pane}
                t.call(operation, viewer=second, undoable_for_secs=20, **params[operation])
                closed = t.events()
                second("client.undo_close")
                reopened = t.events()
                if scenario == "destroy":
                    t.call("attach")
                    grid(None, last=2, desired=())
                    assert [x for x in closed if x[0] == "block_owner_changed"] == [
                        owner(t.bid, "disconnect", previous=ids[0], owner=ids[2]),
                        owner(t.bid, "disconnect", previous=ids[2])], closed
                    assert [p["client_id"] for k, p in closed if k == "client_disconnected"] == ids, closed
                    claim(0, "request")
                    grid(0, last=2, desired=())
                else:
                    grid(1)
                    layout = [] if scenario == "split" else ["window_created", "active_window_changed"]
                    assert [k for k, _ in reopened] == (
                        layout + ["session_view_changed"] + ["block_owner_changed"] * len(restored)
                        + ["session_view_changed"]), reopened
                    for bid in restored:
                        assert owner(bid, "take", owner=ids[1]) in reopened, reopened
                    claim(1, "release")
                    grid(None, last=1)
        print(f"{Path(server).name} matched {scenario} with three different terminal sizes.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        for scenario in ("handoff", "destroy", "close_window", "block.close", "split", "split window"):
            check(server, scenario)
