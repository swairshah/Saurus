#!/usr/bin/env python3
"""Check onboarding methods on disposable Rex and Saurus sockets."""

import argparse
import json
from pathlib import Path

from check_rex_desktop import desktop, wait_for

from compare import REX, SAURUS, endpoint
from reverse import bridge

CREATOR = "com.superlogical.onboarding"


def check(exe):
    with endpoint(exe) as lab:

        def api(name, **kwargs):
            return json.loads(lab("api", "call", name, json.dumps(kwargs)))

        spec = {"flavor": CREATOR + ".onboarding", "options": {"step": "theme"}}
        s = api(
            "session.create",
            label="Welcome",
            initial_windows=[{"layout": {"block": spec}}],
        )
        sid = s["session_id"]
        bid = s["initial_windows"][0]["block_ids"][0]
        pane = dict(block_id=bid, session_id=sid)
        info = api("session.describe_block", **pane)
        assert info["block"]["label"] == "onboarding"
        assert "step_changed" in info["api"]["events"]
        assert api(CREATOR + ".state", **pane) == dict(generation=0, step="theme")
        generation = 0
        last = "theme"
        for step in (
            "theme",
            "system",
            "migrate",
            "devices",
            "finish",
            "x" * 200,
            "",
            "",
        ):
            generation += step != last
            last = step
            expected = dict(generation=generation)
            if step:
                expected["step"] = step
            assert api(CREATOR + ".set_step", **pane, args=dict(step=step)) == expected
            assert api("block.method", **pane, method="state") == expected
        another = api(
            "session.new_block", session_id=sid, flavor=CREATOR + ".onboarding"
        )
        assert api(
            CREATOR + ".state", session_id=sid, block_id=another["block_id"]
        ) == {"generation": 0}
        for a in ({}, {"step": None}, {"step": 42}):
            try:
                api(CREATOR + ".set_step", **pane, args=a)
            except ValueError as e:
                assert "step" in str(e)
            else:
                raise AssertionError(a)
        print(
            f"{exe.split('/')[-1]} passed onboarding state, step changes, idempotence and validation."
        )


def ownership(exe):
    """An open Mac client requests ownership even for the welcome screen."""
    with endpoint(exe) as lab:
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (a, _), bridge(cmd, lab.env, raw=True) as (b, _):
            spec = {"flavor": CREATOR + ".onboarding"}
            layout = {"block": spec}
            session = a("session.create", label="Guide", initial_windows=[{"layout": layout}])
            sid = session["session_id"]
            initial = session["initial_windows"][0]["block_ids"][0]
            first = a("session.attach", session_id=sid)["client_id"]
            second = b("session.attach", session_id=sid)["client_id"]
            assert first and second and first != second
            placed = a("session.new_split", session_id=sid, anchor_id=initial,
                       direction="horizontal", side="after", layout=layout)["block_ids"][0]
            detached = a("session.new_block", session_id=sid, **spec)["block_id"]
            ids = [initial, placed, detached]

            def owners(response):
                return {pane["block_id"]: pane.get("owner") for pane in response["blocks"]}

            assert owners(b("session.list_blocks", session_id=sid)) == {
                initial: None, placed: first, detached: first}
            assert owners(a("session.own_block", session_id=sid, block_ids=[initial])) == {initial: first}
            assert owners(b("session.own_block", session_id=sid, mode="request")) == dict.fromkeys(ids, first)
            a("session.detach", session_id=sid)
            assert owners(b("session.list_blocks", session_id=sid)) == dict.fromkeys(ids, second)
            assert owners(b("session.disown_block", session_id=sid)) == dict.fromkeys(ids)
            print(f"{exe.split('/')[-1]} transferred placed and detached onboarding panes to a waiting client.")


def first_launch(server, reference, populated):
    """Keep the same disposable app identity through two cold launches."""
    app = "Rex" if reference else "Saurus"
    with endpoint(server) as lab:
        def sessions():
            return {s["session_id"]: s["label"] for s in json.loads(lab("ls", "--json"))["sessions"]}

        def blocks(sid):
            response = lab("api", "call", "session.list_blocks", json.dumps({"session_id": sid}))
            return json.loads(response)["blocks"]

        if populated:
            # A name collision must never turn somebody else's shell into our guide.
            lab("new", "Onboarding", "--shell=none", "--", "/bin/cat")
        original = sessions()
        with desktop(lab, reference, fresh=True) as client:
            def visible():
                created = sessions().keys() - original.keys()
                if len(created) == 1:
                    sid, = created
                    panes = blocks(sid)
                    if len(panes) == 1 and panes[0].get("owner") == client:
                        return sid, panes[0]

            sid, pane = wait_for("first launch did not mount its own walkthrough", visible)
            assert sessions() == {**original, sid: "Onboarding"}
            assert pane["creator_name"] == CREATOR and pane["label"] == "Get Started with " + app, pane
            args = {"block_id": pane["block_id"], "session_id": sid, "method": "state"}
            assert json.loads(lab("api", "call", "block.method", json.dumps(args))) == {"generation": 0}
        lab("kill", sid)
        with desktop(lab, reference, fresh=True, reuse=True) as client:
            def terminal():
                for session in sessions():
                    for pane in blocks(session):
                        if pane.get("owner") == client and pane["creator_name"] == "com.superlogical.terminal":
                            return session

            current = wait_for("relaunch did not mount a terminal", terminal)
            remaining = sessions()
            assert len(remaining) == 1 and current in remaining and sid not in remaining
            if populated:
                assert remaining == original
            else:
                assert remaining[current] and remaining[current] not in ("Onboarding", "home")
        print(f"{app}.app on {Path(server).name} opened one walkthrough on "
              f"{'a populated' if populated else 'an empty'} server and returned to a shell after closing it.")


def reopen_guide(server):
    """The palette action returns to the same guide and releases it when hidden."""
    with endpoint(server) as lab:
        work = json.loads(lab("new", "Work", "--json", "--shell=none", "--", "/bin/cat"))
        sid = work["session_id"]
        shell = work["initial_windows"][0]["block_ids"][0]

        def guide():
            sessions = json.loads(lab("ls", "--json"))["sessions"]
            created = [row["session_id"] for row in sessions if row["session_id"] != sid]
            if not created:
                return None, None
            assert len(created) == 1, sessions
            query = json.dumps({"session_id": created[0]})
            pane, = json.loads(lab("api", "call", "session.list_blocks", query))["blocks"]
            return pane["block_id"], pane.get("owner")

        with desktop(lab, False) as client:
            def shell_visible():
                return json.loads(lab("block", "call", "size", "-b", shell)).get("owner") == client

            wait_for("returning client did not select its shell", shell_visible)
            assert guide() == (None, None)
            lab("-C", client, "do", "client.onboarding")
            wait_for("guide was not claimed", lambda: guide()[1] == client)
            pane, _ = guide()
            lab("-C", client, "do", "session.select", "session_id=" + sid)
            wait_for("guide was not released", lambda: shell_visible() and guide() == (pane, None))
            lab("-C", client, "do", "client.onboarding")
            wait_for("existing guide was not reused", lambda: guide() == (pane, client))
        print(f"Saurus.app on {Path(server).name} released and reopened the same walkthrough.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also check fresh copies of Rex.app")
    args = parser.parse_args()
    for exe in (REX, SAURUS):
        check(exe)
        ownership(exe)
        reopen_guide(exe)
        for reference in ([True, False] if args.reference else [False]):
            for populated in (False, True):
                first_launch(exe, reference, populated)
