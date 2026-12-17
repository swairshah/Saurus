#!/usr/bin/env python3
"""Check last-tab behavior in hidden Mac clients with disposable shells and sockets."""

import argparse
import json

from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server, reference):
    name = "Rex" if reference else "Saurus"
    print(f"{name} on {'Rex' if server == REX else 'Saurus'} Server", flush=True)
    with endpoint(server) as lab:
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
                    peer("session.close_window", session_id=sid, window_id=wid, undoable_for_secs=30)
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also compare isolated Rex clients")
    args = parser.parse_args()
    for executable in (SAURUS, REX):
        if args.reference:
            check(executable, True)
        check(executable, False)
