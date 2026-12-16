"""Compare public event sequences on private, disposable Rex and Saurus servers."""

from contextlib import contextmanager
import json
from pathlib import Path

from compare import REX, SAURUS, endpoint
from reverse import bridge

SHELL = "com.superlogical.terminal.shell"
LEAF = {"block": {"flavor": SHELL, "options": {"shell": "none", "command": ["/bin/cat"]}}}


class Trace:
    def __init__(self, lab, send, until, command):
        self.lab, self.send, self.until = lab, send, until
        send("session.attach_all", event_scope="all")
        result = json.loads(lab("new", "events", "--json", "--shell=none", "--", *command))
        self.sid = result["session_id"]
        first = result["initial_windows"][0]
        self.wid, self.bid, self.revision = first["window_id"], first["block_ids"][0], first["revision"]

    @contextmanager
    def viewer(self):
        with bridge([SAURUS, "-S", self.lab.address, "--autostart=false"], self.lab.env, raw=True) as (send, _):
            yield send

    def call(self, name, *, viewer=None, **args):
        return (viewer or self.send)(name if "." in name else "session."+name, session_id=self.sid, **args)

    def events(self, *, through=None):
        # A second request on the observer's connection makes a deterministic
        # barrier even when the first response arrived before its notifications.
        end = self.send.start("session.list") if through is None else None
        found = []
        while True:
            message = self.until(lambda _: True)
            if end is not None and message.get("id") == end:
                return found
            outer = message.get("payload", {})
            if outer.get("type") != "session_event":
                continue
            assert outer["payload"]["session_id"] == self.sid
            event = outer["payload"]["event"]
            if event["type"] == "block_event":
                data = event["payload"]
                if data["name"] == "child_exited":
                    assert data["creator_name"] == "com.superlogical.terminal"
                    found.append(("child_exited", data["block_id"], data["payload"]))
            else:
                found.append((event["type"], event.get("payload", {})))
            if event["type"] == through:
                return found

    def view(self):
        self.revision += 1
        return "session_view_changed", {"revision": self.revision}

    def expect(self, *expected):
        actual = self.events()
        assert actual == list(expected), (expected, actual)

    def connect(self, viewer=None):
        cid = self.call("attach", viewer=viewer)["client_id"]
        (kind, fields), = self.events()
        assert kind == "client_connected" and set(fields) == {"client_id", "principal", "connected_at"}
        assert fields["client_id"] == cid
        return cid


def desktop_scope(server):
    """Keep session discovery and pane events without global CLI presence."""
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, until):
        send("session.bootstrap", event_scope="session", attach_session_ids=[])

        def through(kind):
            while True:
                outer = until(lambda m: m["type"] == "event")["payload"]
                assert outer["type"] not in ("client_joined", "client_left"), outer["type"]
                payload = outer["payload"]
                assert payload.get("session", payload)["session_id"] == sid
                if outer["type"] == kind or payload.get("event", {}).get("type") == kind:
                    return

        sid = json.loads(lab("new", "desktop", "--json", "--shell=none", "--", "/bin/cat"))["session_id"]
        through("session_created")
        send("session.attach", session_id=sid)
        through("client_connected")
        lab("session", "rename", sid, "renamed")
        through("client_connected")
        through("session_label_changed")
        through("client_disconnected")
        lab("kill", sid)
        through("session_destroyed")
        print(f"{Path(server).name} delivered desktop events without duplicate CLI presence.")


def owner(bid, reason, **changes):
    return "block_owner_changed", dict(block_id=bid, reason=reason, **changes)


def ownership(t):
    first, bid = t.connect(), t.bid
    t.call("own_block", block_ids=[bid], mode="request")
    t.expect(owner(bid, "request", owner=first), t.view())
    t.call("own_block", block_ids=[bid], mode="request")
    t.expect()
    with t.viewer() as other:
        second = t.connect(other)
        t.call("own_block", viewer=other, block_ids=[bid], mode="request")
        t.expect()
        t.call("disown_block", block_ids=[bid])
        t.expect(owner(bid, "disown", previous=first, owner=second), t.view())
        t.call("own_block", block_ids=[bid], mode="take")
        t.expect(owner(bid, "take", previous=second, owner=first), t.view())
        t.call("own_block", viewer=other, block_ids=[bid], mode="take")
        t.expect(owner(bid, "take", previous=first, owner=second), t.view())
        t.call("detach", viewer=other)
        returned, changed, (kind, data) = t.events()
        assert returned == owner(bid, "disconnect", previous=second, owner=first)
        assert changed == t.view() and kind == "client_disconnected"
        assert set(data) == {"client_id", "principal"} and data["client_id"] == second
        t.connect(other)
        t.call("own_block", viewer=other, block_ids=[bid], mode="take")
        t.expect(owner(bid, "take", previous=first, owner=second), t.view())

    # A dropped connection hands over the terminal but leaves the original
    # client visible and unavailable for actions during its recovery window.
    (kind, data), returned, changed = t.events(through="session_view_changed")
    assert kind == "client_connection_changed" and data["client_id"] == second
    assert data["connection_state"] == "lost" and data["connection_lost_at"] and data["principal"]
    assert returned == owner(bid, "lost", previous=second, owner=first) and changed == t.view()
    client = t.send("client.inspect", client_id=second)["client"]
    for key in ("connection_state", "connection_lost_at", "principal"):
        assert client[key] == data[key]
    for rows in (t.send("client.list"), t.call("list_clients")):
        row, = [r for r in rows["clients"] if r["client_id"] == second]
        assert row["connection_state"] == "lost" and row["connection_lost_at"] == data["connection_lost_at"]
    attempt = t.send.start("client.perform", client_id=second, action="client.tab.next")
    t.send.finish(attempt, "client_unavailable")
    assert t.call("view")["revision"] == t.revision


def block(bid, label="shell", reason=None):
    data = dict(block_id=bid, flavor=SHELL, creator_name="com.superlogical.terminal", label=label)
    if reason:
        return "block_closed", dict(data, reason=reason)
    return "block_created", data


def layout(t):
    cid, bid, wid = t.connect(), t.bid, t.wid
    t.call("set_window_label", window_id=wid, label="first")
    t.expect(("window_label_changed", dict(window_id=wid, label="first")), t.view())
    t.call("set_block_label", block_id=bid, label="main")
    t.expect(t.view())
    t.call("set_label", label="rename")
    t.expect(("session_label_changed", {"label": "rename"}), t.view())

    nested = {"split": dict(direction="vertical", ratio=.55, before=LEAF, after=LEAF)}
    result = t.call("new_split", anchor_id=bid, direction="horizontal", side="after",
                    ratio=.5, layout=nested, focus=True)
    a, b = result["block_ids"]
    t.expect(block(a), owner(a, "create", owner=cid), block(b), owner(b, "create", owner=cid), t.view())
    t.call("focus_block", block_id=bid)
    t.expect(t.view())
    t.call("disown_block", block_ids=[a, b])
    t.expect(owner(a, "disown", previous=cid), owner(b, "disown", previous=cid), t.view())
    t.call("own_block", block_ids=[a, b], mode="request")
    t.expect(owner(a, "request", owner=cid), owner(b, "request", owner=cid), t.view())
    t.call("block.close", block_id=b)
    t.expect(t.view(), block(b, reason="request"))

    detached = t.call("new_block", **LEAF["block"])
    d = detached["block_id"]
    t.expect(block(d), owner(d, "create", owner=cid))
    assert t.call("block.close", block_id=d)["revision"] == detached["revision"] == t.revision
    t.expect(block(d, reason="request"))

    for focus in (False, True):
        tab = t.call("new_window", layout=LEAF, focus=focus, window_label="extra")
        w, k = tab["window_id"], tab["block_ids"][0]
        def active(key):
            return [("active_window_changed", {"window_id": key})] if focus else []
        t.expect(block(k), owner(k, "create", owner=cid), ("window_created", dict(window_id=w, label="extra")),
                 *active(w), t.view())
        t.call("close_window", window_id=w)
        t.expect(("window_closed", {"window_id": w}), *active(wid), t.view(), block(k, reason="request"))

    t.call("close_window", window_id=wid, keep_session=True)
    t.expect(("window_closed", {"window_id": wid}), ("active_window_changed", {}), t.view(),
             block(bid, "main", "request"), block(a, reason="request"))
    assert not t.call("view").get("windows")


def zoom(t):
    t.connect()
    a = t.bid
    b = t.call("new_split", anchor_id=a, direction="horizontal", side="after",
               layout=LEAF, focus=False)["block_ids"][0]
    c = t.call("new_layer", window_id=t.wid, bounds=[.2, .1, .5, .5],
               layout=LEAF, focus=False)["block_ids"][0]
    extra = t.call("new_window", layout=LEAF, focus=False)
    t.revision = extra["revision"]
    t.events()

    def check(block, zoomed, tiled, revisions, *, window=None, focus=False, **kwargs):
        result = t.call("focus_block" if focus else "zoom_block", block_id=block, **kwargs)
        active = [("active_window_changed", {"window_id": window})] if window else []
        t.expect(*active, *(t.view() for _ in range(revisions)))
        assert result["revision"] == t.revision
        if not focus:
            assert result["zoomed"] == bool(zoomed) and result["block_id"] == block
        view = t.call("view")
        tab = next(w for w in view["windows"] if w["window_id"] == view["active_window_id"])
        assert tab["focused_block_id"] == block
        assert tab.get("zoomed_block_id") == zoomed and tab.get("tiled_zoomed_block_id") == tiled

    check(a, a, a, 1, zoom=True)
    check(a, a, a, 0, zoom=True)
    check(c, None, a, 1, focus=True)
    check(c, c, a, 1)
    check(a, a, a, 1, zoom=True)
    check(c, c, a, 2)
    check(a, None, None, 2)  # Return to the zoomed tile, then toggle it off.
    check(b, b, b, 2)
    check(a, None, None, 1, focus=True)
    check(a, None, None, 0, zoom=False)
    other = extra["block_ids"][0]
    check(other, other, other, 2, window=extra["window_id"])
    check(a, None, None, 1, window=t.wid, zoom=False)
    check(other, other, other, 1, window=extra["window_id"], zoom=True)


def destroy(t):
    t.connect()
    other = t.call("new_split", anchor_id=t.bid, direction="horizontal",
                   side="after", layout=LEAF, focus=True)["block_ids"][0]
    detached = t.call("new_block", **LEAF["block"])["block_id"]
    before = t.call("view")["revision"]
    t.events()
    t.call("destroy")
    disconnected, view, *closed = t.events()
    assert disconnected[0] == "client_disconnected", disconnected
    # Only the two placed panes advance the layout revision. A detached
    # terminal still has to tell scripts it closed with its parent session.
    assert view == ("session_view_changed", {"revision": before + 2}), view
    assert len(closed) == 3, closed
    for bid in (t.bid, other, detached):
        assert block(bid, reason="session") in closed, closed


def exit_last(t):
    t.connect()
    t.call("block.method", block_id=t.bid, method="write", args={"data": "exit\r"})
    events = t.events(through="block_closed")
    assert events == [
        ("child_exited", t.bid, {"exit_code": 5, "error": "exit status 5"}),
        ("window_closed", {"window_id": t.wid}), ("active_window_changed", {}),
        t.view(), block(t.bid, reason="exit"),
    ], events
    view = t.call("view")
    assert not view.get("windows") and view["revision"] == t.revision


if __name__ == "__main__":
    for server in (REX, SAURUS):
        desktop_scope(server)
        for case in (ownership, layout, zoom, destroy, exit_last):
            command = ("/bin/sh", "-c", "read line; sleep .4; exit 5") if case is exit_last else ("/bin/cat",)
            with endpoint(server) as lab, bridge(
                [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
            ) as (send, until):
                case(Trace(lab, send, until, command))
                print(f"{Path(server).name} matched {case.__name__} events and revisions.")
