#!/usr/bin/env python3
"""Check onboarding methods on disposable Rex and Saurus sockets."""

import json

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


if __name__ == "__main__":
    for exe in (REX, SAURUS):
        check(exe)
        ownership(exe)
