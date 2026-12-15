#!/usr/bin/env python3
"""Check onboarding methods on disposable Rex and Saurus sockets."""

import json

from compare import REX, SAURUS, endpoint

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


if __name__ == "__main__":
    for exe in (REX, SAURUS):
        check(exe)
