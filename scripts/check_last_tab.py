#!/usr/bin/env python3
"""Check last-tab behavior in hidden Mac clients with disposable shells and sockets."""

import argparse
import json
import time

from check_action_context import actions
from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server, reference):
    name = "Rex" if reference else "Saurus"
    with endpoint(server) as lab:
        revision = json.loads(lab("api", "call", "server.version", "{}"))["api_revision"]
        print(f"{name} on {'Saurus' if server == SAURUS else 'Rex'} Server API {revision}", flush=True)

        def new(label):
            row = json.loads(lab("new", label, "--json", "--shell=none", "--", "/bin/sh", "-i"))
            window = row["initial_windows"][0]
            return row["session_id"], window["window_id"], window["block_ids"][0]

        def sessions():
            return {row["session_id"] for row in json.loads(lab("ls", "--json"))["sessions"]}

        def windows(sid):
            return json.loads(lab("session", "inspect", sid, "--json")).get("windows") or []

        def pid(bid):
            return json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]

        work, _, original = new("Work")
        survivor = pid(original)
        with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
            wait_for("registered desktop", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))

            def perform(action, *args):
                lab("-C", client, "do", action, *args)

            def select(sid):
                perform("session.select", "session_id=" + sid)

            kept = set()
            for keep in (True, False):
                mode = "keep_session" if keep else "close_session"
                perform("client.setting.interface.tab_closing.last_tab", "value=" + mode)
                # A program exit and a separate control client closing a window
                # both bypass the desktop's own close action.
                for event in ("exit", "external"):
                    sid, wid, bid = new(mode + "-" + event)
                    select(sid)
                    if event == "exit":
                        lab("send", "-b", bid, "--submit", "exit")
                    else:
                        lab("api", "call", "session.close_window",
                            json.dumps(dict(session_id=sid, window_id=wid)))
                    if keep:
                        wait_for("retain " + event, lambda: not windows(sid))
                        kept.add(sid)
                    else:
                        wait_for("remove " + event, lambda: sid not in sessions())
                    select(work)
                    assert sessions() == kept | {work}
                print(" ", mode, "on exit and external close passed", flush=True)

                if reference:
                    continue
                for action in ("client.tab.close", "pane.close"):
                    sid, _, bid = new(mode + "-" + action)
                    select(sid)
                    before = pid(bid)
                    perform(action)
                    if keep:
                        wait_for("retain after " + action, lambda: not windows(sid))
                    else:
                        wait_for("remove after " + action, lambda: sid not in sessions())
                    perform("session.undo_close")
                    wait_for("undo " + action, lambda: sid in sessions() and windows(sid))
                    assert pid(bid) == before, "Undo must restore the original terminal"
                    select(work)
                    # Drop the restored session explicitly so the next case
                    # starts with just the survivor and the retained sessions.
                    lab("api", "call", "session.destroy", json.dumps(dict(session_id=sid)))
                    assert sessions() == kept | {work}
                print(" ", mode, "preserved both shell PIDs across Undo Close", flush=True)

            assert pid(original) == survivor and all(not windows(sid) for sid in kept)
            if not reference:
                # A second client owning an undoable close has no visible
                # block in session.list_blocks until the shell returns.
                sid, wid, bid = new("Held")
                select(sid)
                before = pid(bid)
                with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (peer, _):
                    peer("session.attach", session_id=sid)
                    # This second client speaks the server's raw protocol.
                    hold = dict(undoable=True) if revision < 33 else dict(undoable_for_secs=30)
                    peer("session.close_window", session_id=sid, window_id=wid, **hold)
                    assert not windows(sid)
                    # Selecting a later creation ensures the observer has
                    # processed a snapshot containing the empty session.
                    marker, _, _ = new("After")
                    select(marker)
                    select(sid)
                    assert peer("client.undo_close")["block_id"] == bid
                    assert pid(bid) == before
                print("  Another client's Undo Close kept its shell", flush=True)
                expected = kept | {work, sid, marker}
                for sid in kept:
                    select(sid)
                    perform("client.tab.new")
                    wait_for("New Tab in retained session", lambda: len(windows(sid)) == 1)
                    assert sessions() == expected
                print("  New Tab reused both retained session IDs", flush=True)


def check_others(server, reference):
    # A quiet foreground process lets the hidden Rex client perform its
    # own close actions without relying on a visible confirmation dialog.
    with endpoint(server) as lab:
        for name in ("Work", "Range"):
            lab("new", name, "--shell=none", "--", "/bin/cat")
        for name in ("B", "C", "D"):
            lab("window", "new", name, "-s", "Range", "--shell=none", "--", "/bin/cat")
        view = json.loads(lab("session", "inspect", "Range", "--json"))
        sid = view["session_id"]
        ids = [w["window_id"] for w in view["windows"]]

        def processes():
            return [json.loads(lab("block", "call", "process", "-b", w["focused_block_id"]))["child"]["pid"]
                    for w in view["windows"]]

        def order():
            if not any(s["session_id"] == sid for s in json.loads(lab("ls", "--json"))["sessions"]):
                return None
            current = json.loads(lab("session", "inspect", sid, "--json"))
            return [ids.index(w["window_id"]) for w in current.get("windows") or []]

        before = processes()
        with actions(lab, reference) as perform:
            for keep in (False, True):
                perform("client.setting.interface.tab_closing.last_tab",
                        value="keep_session" if keep else "close_session")
                perform("session.select", session_id=sid, window_id=ids[1])
                perform("client.tab.close_others")
                wait_for("Close Other Tabs", lambda: order() == [1])
                perform("client.tab.close")
                wait_for("final tab", lambda: order() == ([] if keep else None))
                for expected in ([1], [1, 3], [1, 2, 3], [0, 1, 2, 3]):
                    perform("session.undo_close")
                    wait_for(f"restore {expected}", lambda: order() == expected)
                assert processes() == before
        print("  Close Other Tabs and four undos preserved order and all PIDs", flush=True)


def check_unopened(server, reference):
    """Only output after connection should protect an unopened tab."""
    for changed in (False, True):
        with endpoint(server) as lab:
            work = json.loads(lab("new", "Work", "--json", "--shell=none", "--", "/bin/cat"))
            sid = work["session_id"]
            active = work["initial_windows"][0]
            hidden = json.loads(lab("window", "new", "Build", "-s", sid, "--focus=false",
                                    "--json", "--shell=none", "--", "/bin/sh", "-c",
                                    "stty raw -echo; printf history; exec /bin/cat"))
            bid = hidden["block_ids"][0]

            def windows():
                state = json.loads(lab("session", "inspect", sid, "--json"))
                return [w["window_id"] for w in state["windows"]]

            def size(block):
                return json.loads(lab("block", "call", "size", "-b", block))

            def screen():
                return lab("capture", "-b", bid, "--trim").strip()

            wait_for("preexisting history", lambda: screen() == "history")
            with actions(lab, reference) as perform:
                perform("session.select", session_id=sid, window_id=active["window_id"])
                wait_for("foreground grid", lambda: size(active["block_ids"][0]).get("desired"))
                assert not size(bid).get("desired")
                if changed:
                    lab("send", "-b", bid, "new")
                    wait_for("hidden output", lambda: screen() == "historynew")
                    time.sleep(.5)
                perform("client.tab.close_others")
                if changed:
                    # A hidden confirmation sheet has no user to dismiss it.
                    time.sleep(.8)
                    assert windows() == [active["window_id"], hidden["window_id"]]
                    assert not size(bid).get("desired")
                else:
                    wait_for("close quiet sibling", lambda: windows() == [active["window_id"]])
    print("  Close Other Tabs distinguished history from new output without taking the hidden grid.")


def check_concurrent_split(server):
    with endpoint(server) as lab:
        row = json.loads(lab("new", "Review", "--json", "--shell=none", "--", "/bin/cat"))
        sid, window = row["session_id"], row["initial_windows"][0]
        bid = window["block_ids"][0]
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (app, until):
            app("saurus.subscribe", label="review")
            until(lambda msg: msg["type"] == "state")
            # This CLI connection adds a pane after the desktop has
            # reviewed the original tab, before the close reaches the server.
            lab("split", "-b", bid, "--shell=none", "--", "/bin/cat")
            params = dict(session_id=sid, window_id=window["window_id"])
            pending = app.start("session.close_window", last_tab_blocks=[bid], **params)
            app.finish(pending, error="conflict")
            blocks = json.loads(lab("block", "ls", "-s", sid, "--json"))["blocks"]
            ids = [b["block_id"] for b in blocks]
            assert len(ids) == 2 and bid in ids
            app("session.close_window", last_tab_blocks=ids, **params)
            wait_for("close after renewed review", lambda: sid not in lab("ls", "--json"))
        print("  A second client's new split survived a stale close", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also compare isolated Rex clients")
    parser.add_argument("--rex-server", default=REX, help="launch this Rex server binary while keeping the current CLI")
    args = parser.parse_args()
    for executable in (SAURUS, args.rex_server):
        if args.reference:
            check(executable, True)
            check_others(executable, True)
            check_unopened(executable, True)
        check(executable, False)
        check_others(executable, False)
        check_unopened(executable, False)
        check_concurrent_split(executable)
