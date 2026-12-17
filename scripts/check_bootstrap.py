"""Check desktop startup selection and stream ticket ownership in private profiles."""

import json
import os
from pathlib import Path
from uuid import uuid4

from check_routes import cli, run
from compare import REX, SAURUS, endpoint
from reverse import bridge

TERMINAL = {"creator_name": "com.superlogical.terminal", "data_ref_id": "terminal"}


def placed_panes(exe):
    """A saved tab can be behind another tab, zoomed split or minimized layer."""
    leaf = {"block": {"flavor": "com.superlogical.terminal.shell",
                      "options": {"command": ["/bin/cat"], "shell": "none"}}}
    protocol = "rex.data.terminal.v1"
    explicit = dict(TERMINAL, subprotocol=protocol)
    preview = dict(TERMINAL, data_ref_id="preview")
    with endpoint(exe) as lab, bridge(cli(lab), lab.env, raw=True) as (send, _):
        created = send("session.create", label="work", initial_windows=[{"layout": leaf}] * 2)
        sid = created["session_id"]
        first, last = created["initial_windows"]
        left, = last["block_ids"]

        def session(method, **options):
            return send("session." + method, session_id=sid, **options)

        session("attach")
        split = session("new_split", anchor_id=left, layout=leaf, direction="horizontal", side="before")
        layer = session("new_layer", window_id=last["window_id"], layout=leaf,
                        bounds=[0.2, 0.1, 0.4, 0.6])
        session("new_block", **leaf["block"])  # Detached jobs are outside the view.
        order = first["block_ids"] + split["block_ids"] + [left] + layer["block_ids"]

        def verify():
            for opts in ({"preferred_session_id": sid}, {"attach_session_ids": [sid]}):
                with bridge(cli(lab), lab.env, raw=True) as (ask, _):
                    result = ask("session.bootstrap", event_scope="session", **opts,
                                 data_tickets=[TERMINAL, preview, explicit, preview, explicit])
                    tickets = result["data_tickets"]
                    assert [(t["block_id"], t["data_ref_id"], t.get("subprotocol")) for t in tickets] == [
                        (bid, spec["data_ref_id"], spec.get("subprotocol"))
                        for bid in order for spec in (TERMINAL, preview, explicit)]
                    assert all(t["session_id"] == sid for t in tickets)
                    assert len({t["ticket"] for t in tickets}) == len(tickets)

        verify()
        session("set_layer_state", layer_id=layer["layer_id"], state="minimized")
        session("zoom_block", block_id=left)
        verify()
        session("focus_window", window_id=first["window_id"])
        verify()
        print(f"{Path(exe).name} covered inactive tabs, zoom, minimized layers and duplicate protocols.")


def check(exe):
    with endpoint(exe) as lab:
        with bridge(cli(lab), lab.env, raw=True) as (send, _):
            empty = send("session.bootstrap", event_scope="all")
            assert empty["selected_session"] is None and not empty["attach_all"]["sessions"]
            assert "attached_sessions" not in empty and "data_tickets" not in empty
        made = [json.loads(run(lab, "new", f"group{i}", "--shell=none", "--json", "--", "/bin/cat"))
                for i in range(3)]
        ids = [v["session_id"] for v in made]
        panes = [v["block_id"] for v in made]
        missing = "session:" + str(uuid4())
        # Each row contains the options, the selected index (if any), and
        # the expected explicit attachments in the client's requested order.
        cases = [
            ({}, 0, []),
            ({"preferred_session_id": ids[1]}, 1, []),
            ({"preferred_session_id": missing}, 0, []),
            ({"attach_session_ids": None}, 0, []),
            ({"attach_session_ids": []}, None, []),
            ({"attach_session_ids": [missing]}, None, []),
            ({"attach_session_ids": [ids[2], missing, ids[0], ids[2]],
              "preferred_session_id": ids[0]}, None, [2, 0]),
            ({"attach_session_ids": [ids[1]], "preferred_session_id": ids[0]}, None, [1]),
        ]
        for options, selected, expected in cases:
            with bridge(cli(lab), lab.env, raw=True) as (send, _):
                result = send("session.bootstrap", event_scope="all", data_tickets=[TERMINAL], **options)
                assert [s["session_id"] for s in result["attach_all"]["sessions"]] == ids
                one = result["selected_session"]
                assert (one is None) == (selected is None)
                assert ("attached_sessions" in result) == bool(expected)
                attachments = result.get("attached_sessions", []) if one is None else [one]
                order = expected if selected is None else [selected]
                for field in ("view", "session"):
                    assert [a[field]["session_id"] for a in attachments] == [ids[i] for i in order]
                assert ("data_tickets" in result) == bool(order)
                tickets = result.get("data_tickets", [])
                assert [(t["session_id"], t["block_id"]) for t in tickets] == [
                    (ids[i], panes[i]) for i in order
                ]
                assert len({t["ticket"] for t in tickets}) == len(order)
        invalid = [
            {}, {"event_scope": "other"}, {"event_scope": "all", "attach_session_ids": ["bad"]},
            {"event_scope": "all", "preferred_session_id": "session:bad"},
            {"event_scope": "all", "data_tickets": [{}]},
            {"event_scope": "all", "data_tickets": [dict(TERMINAL, data_ref_id="界" * 86)]},
            {"event_scope": "all", "data_tickets": [dict(TERMINAL, subprotocol="a b")]},
            {"event_scope": "all", "data_tickets": [TERMINAL] * 9},
        ]
        with bridge(cli(lab), lab.env, raw=True) as (send, _):
            for options in invalid:
                send.finish(send.start("session.bootstrap", **options), error="bad_request")
        print(f"{Path(exe).name} passed empty startup, {len(cases)} selections and {len(invalid)} invalid requests.")

        # One client stays online while the other's session list goes stale.
        run(lab, "kill", ids[0])
        fresh = json.loads(run(lab, "new", "fresh", "--shell=none", "--json", "--", "/bin/cat"))
        live = [ids[1], ids[2], fresh["session_id"]]
        with bridge(cli(lab), lab.env) as (first, read), bridge(cli(lab), lab.env) as (back, wait):
            first("saurus.subscribe", label="Online", preferred_session_id=live[2])
            assert read(lambda m: m["type"] == "state")["state"]["active_session_id"] == live[2]
            back("saurus.subscribe", label="Returning", attach_session_ids=ids, preferred_session_id=ids[1])
            state = wait(lambda m: m["type"] == "state")["state"]
            assert state["active_session_id"] == ids[1]
            assert [s["session_id"] for s in state["sessions"]] == live
            assert all(s["windows"][0]["layers"][0]["blocks"] for s in state["sessions"])
            run(lab, "session", "rename", "group1", "renamed")
            changed = wait(lambda m: m["type"] == "state" and
                           m["state"]["sessions"][0]["label"] == "renamed")
            assert changed["state"]["active_session_id"] == ids[1]
            assert first("saurus.state")["state"]["active_session_id"] == live[2]
            back("session.focus_block", block_id=panes[2])
            assert back("saurus.state")["state"]["active_session_id"] == ids[2]
        print(f"{Path(exe).name} restored a stale directory without moving the other client's selection.")


if __name__ == "__main__":
    check(SAURUS)
    placed_panes(SAURUS)
    if os.access(REX, os.X_OK):
        check(REX)
        placed_panes(REX)
