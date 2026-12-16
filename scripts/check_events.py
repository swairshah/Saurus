"""Compare public event sequences on private, disposable Rex and Saurus servers."""

from contextlib import contextmanager
import json
from pathlib import Path

from compare import REX, SAURUS, endpoint
from reverse import bridge

SHELL = "com.superlogical.terminal.shell"
LEAF = {"block": {"flavor": SHELL, "options": {"shell": "none", "command": ["/bin/cat"]}}}


class Trace:
    def __init__(self, lab, send, until):
        self.lab, self.send, self.until = lab, send, until
        send("session.attach_all", event_scope="all")
        result = json.loads(lab("new", "events", "--json", "--shell=none", "--", "/bin/cat"))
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
            if event["type"] != "block_event":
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

    # Rex retains a disconnected peer during a grace period. Compare through
    # the handoff, independent of the time of final peer removal.
    (kind, data), returned, changed = t.events(through="session_view_changed")
    assert kind == "client_connection_changed" and data["client_id"] == second
    assert data["connection_state"] == "lost" and data["connection_lost_at"] and data["principal"]
    assert returned == owner(bid, "lost", previous=second, owner=first) and changed == t.view()
    assert t.call("view")["revision"] == t.revision


if __name__ == "__main__":
    for server in (REX, SAURUS):
        with endpoint(server) as lab, bridge(
            [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
        ) as (send, until):
            ownership(Trace(lab, send, until))
            print(f"{Path(server).name} matched requests, takeovers, detach, loss and handoff revisions.")
