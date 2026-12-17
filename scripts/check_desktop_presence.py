"""Compare a Mac helper's public session events with real Rex and Saurus servers."""

from datetime import datetime
from pathlib import Path
import re
import select
import subprocess
import time

from check_events import LEAF
from compare import REX, SAURUS, endpoint
from reverse import bridge


def instant(value):
    # Go omits trailing fractional zeros. Python 3.10 needs a fixed width.
    value = re.sub(r"\.(\d+)", lambda m: "." + m.group(1).ljust(6, "0")[:6], value)
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def check(server):
    with endpoint(server) as lab:
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (watch, until):
            one, two = [watch("session.create", label=name)["session_id"] for name in ("One", "Two")]
            # A scoped participant query must never broaden to the full directory.
            def rejected(method, code, status, **args):
                error = watch.finish(watch.start(method, **args), error=code)
                assert error["status"] == status, error

            participants = "session.list_clients"
            rejected(participants, "bad_request", 400)
            rejected(participants, "bad_request", 400, session_id="One")
            rejected(participants, "conflict", 409, session_id=one)
            rejected("client.list", "bad_request", 400, session_id="")
            rejected("client.list", "bad_request", 400, kinds="app")
            watch("session.attach_all", event_scope="all")
            joined = {}

            def expect(names, sessions=(), state="connected", *, simultaneous=0):
                # A public bridge attaches a new session asynchronously.
                # Wait for the directory, then drain events through a reply.
                deadline = time.monotonic() + 5
                while True:
                    rows = watch("client.list", kinds=["app"])["clients"]
                    if state is None:
                        ready = not rows
                    else:
                        ready = (len(rows) == 1 and rows[0]["connection_state"] == state
                                 and set(rows[0].get("session_ids", [])) == set(sessions))
                    if ready:
                        break
                    assert time.monotonic() < deadline, (names, sessions, rows)
                    time.sleep(.01)
                end = watch.start("session.list")
                got = []
                while True:
                    msg = until(lambda _: True)
                    if msg.get("id") == end:
                        break
                    frame = msg["payload"]
                    data = frame.get("payload", {})
                    sid = data.get("session_id") or data.get("session", {}).get("session_id")
                    if frame["type"] == "session_event":
                        frame = data["event"]
                        data = frame.get("payload", {})
                    kind = frame["type"]
                    # On both servers the new terminal's first process sample
                    # can arrive on either side of the close or undo reply.
                    if kind == "block_event" and data.get("name") == "process_changed":
                        continue
                    if kind in ("client_joined", "client_changed"):
                        client = data["client"]
                        assert client["client_id"] == cid
                        assert client["info"].get("label") == rows[0]["info"].get("label")
                        assert client["principal"] == rows[0]["principal"]
                    elif kind.startswith("client_"):
                        assert data["client_id"] == cid
                        if kind != "client_left":
                            assert data["principal"] == principal, (kind, data)
                        if kind == "client_connected":
                            assert sid not in joined
                            joined[sid] = data["connected_at"]
                            assert instant(joined[sid]) > instant(started)
                        elif kind == "client_disconnected":
                            del joined[sid]
                        elif kind == "client_connection_changed":
                            assert data["connection_state"] == state
                            assert data.get("connection_lost_at") == rows[0].get("connection_lost_at")
                    got.append((kind, sid))
                # Rex walks a map when one connection leaves several sessions.
                # The per-session notifications still precede client_left.
                assert (sorted(got[:simultaneous]) == sorted(names[:simultaneous])
                        and got[simultaneous:] == names[simultaneous:]), (got, names)
                assert set(joined) == set(sessions)
                for sid, stamp in joined.items():
                    rows = watch(participants, session_id=sid)["clients"]
                    participant, = [p for p in rows if p["client_id"] == cid]
                    assert "session_ids" not in participant and participant["connected_at"] == stamp
                    assert participant["connection_state"] == state and participant["principal"] == principal

            connect, leave = "client_connected", "client_disconnected"
            added, removed = "session_created", "session_destroyed"
            change = ("client_changed", None)
            status = "client_connection_changed"
            with bridge(cmd, lab.env, recovery_token="") as (send, read):
                hello = read(lambda m: m["type"] == "saurus.recovery")
                cid = hello["client_id"]
                initial = watch("client.inspect", client_id=cid)["client"]
                started, principal = initial["connected_at"], initial["principal"]
                expect([("client_joined", None)])
                send("saurus.subscribe", label="Desktop")
                expect([change, (connect, one), (connect, two)], [one, two])
                upper = "session:" + one.removeprefix("session:").upper()
                assert watch(participants, session_id=upper, kinds=["cli"])["clients"][0]["client_id"] == cid
                assert watch("client.list", session_id=upper, kinds=["app"])["clients"][0]["client_id"] == cid
                send("saurus.subscribe", label="Desktop")
                expect([], [one, two])
                # Close the final tab via the same reviewed request used by the Mac.
                target = send("session.create", label="Target", initial_windows=[{"layout": LEAF}])
                sid, window = target["session_id"], target["initial_windows"][0]
                expect([(added, sid), (connect, sid)], [one, two, sid])
                send("session.close_window", session_id=sid, window_id=window["window_id"],
                     last_tab_blocks=window["block_ids"], keep_session=False, undoable_for_secs=30)
                expect([(leave, sid), (removed, sid)], [one, two])
                undo = send("client.undo_close")
                assert undo["session_id"] == sid and undo["window_id"] == window["window_id"]
                expect([(added, sid), (connect, sid)], [one, two, sid])
                watch("session.destroy", session_id=two)
                expect([(leave, two), (removed, two)], [one, sid])
                rejected(participants, "session_not_found", 404, session_id=two)
                assert watch("client.list", session_id=two)["clients"] == []

            # EOF simulates transport loss. An explicit quit is tested after recovery.
            expect([(status, one), (status, sid)], [one, sid], "lost", simultaneous=2)
            watch("session.destroy", session_id=sid)
            later = watch("session.create", label="Later")["session_id"]
            expect([(leave, sid), ("session_view_changed", sid), ("block_closed", sid),
                    (removed, sid), (added, later)], [one], "lost")
            with bridge(cmd, lab.env, recovery_token=hello["token"], disconnect=True) as (send, read):
                resumed = read(lambda m: m["type"] == "saurus.recovery")
                assert resumed["resumed"] and resumed["client_id"] == cid
                assert send("server.whoami")["principal"]["pid"] != principal["pid"]
                expect([(status, one), change], [one])
                send("saurus.subscribe", label="Desktop")
                expect([change, (connect, later)], [one, later])
            expect([(leave, one), (leave, later), ("client_left", None)], state=None, simultaneous=2)
            print(Path(server).name, "matched subscription, last-tab undo, outage edits, recovery and quit.")


def lua(server, client):
    source = """
    local participant
    rex.on("client_connected", function(ctx, ev)
      participant = ev.client_id
      assert(ctx.session_id == rex.session_id and ev.payload.client_id == participant)
      assert(ctx.client_id == participant and ev.source == "session")
      print("joined", participant)
    end)
    rex.on("client_disconnected", function(ctx, ev)
      assert(ev.client_id == participant and ctx.session_id == rex.session_id)
      print("left", ev.client_id)
      rex.stop()
    end)
    """
    with endpoint(server) as lab:
        lab("new", "Lab", "--shell=none", "--", "/bin/cat")
        base = [client, "-S", lab.address, "--autostart=false", "do", "-s", "Lab"]
        wait = """
        local event, ctx = rex.wait("client_connected", {}, 1)
        assert(event and event.source == "session" and ctx.session_id == rex.session_id)
        assert(event.client_id and event.client_id == ctx.client_id)
        """
        subprocess.run([*base, "-e", wait], cwd=lab.home, env=lab.env, timeout=5, check=True)
        cmd = [*base, "-e", source, "--fail-fast", "--for=5s"]
        with subprocess.Popen(cmd, cwd=lab.home, env=lab.env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as listener:
            assert select.select([listener.stderr], [], [], 5)[0]
            ready = listener.stderr.readline()
            assert "listening:" in ready, ready
            with bridge([SAURUS, "-S", lab.address], lab.env, recovery_token="", disconnect=True) as (send, read):
                cid = read(lambda m: m["type"] == "saurus.recovery")["client_id"]
                send("saurus.subscribe", label="Desktop")
            out, err = listener.communicate(timeout=7)
            lines = out.splitlines()
            assert not listener.returncode and len(lines) == 3, (out, err)
            assert lines[0].startswith("joined\tclient:") and lines[0] != lines[1], lines
            assert lines[1:] == [f"joined\t{cid}", f"left\t{cid}"], (out, err)
            print(Path(client).name, "Lua on", Path(server).name, "received its own join and both desktop events.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
        for client in (REX, SAURUS):
            lua(server, client)
