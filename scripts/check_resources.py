#!/usr/bin/env python3
"""Exercise public resource commands on fresh endpoints with both CLIs."""
import json
import subprocess

from compare import REX, SAURUS, endpoint


def exercise(exe, server):
    with endpoint(server) as test:
        def call(*args, expect_error=False, stdin=None):
            result = subprocess.run(
                [exe, "-S", test.address, "--autostart=false", *args],
                cwd=test.home, env=test.env, capture_output=True, text=True,
                timeout=8, input=stdin,
            )
            if bool(result.returncode) != expect_error:
                raise AssertionError((args, result.returncode, result.stderr[:350]))
            return result.stdout

        def get(*args):
            return json.loads(call(*args, "--json"))

        def order(s):
            return [w["label"] for w in get("window", "ls", "-s", s)["windows"]]

        def sessions():
            return [s["label"] for s in get("session", "ls")["sessions"]]

        cmd = ["--shell=none", "--", "/bin/cat"]
        for label in ["alpha", "beta", "gamma"]:
            call("session", "new", label, "--window", "main", *cmd)
        call("session", "move", "gamma", "--index", "1")
        call("session", "move", "beta", "--before", "alpha")
        assert sessions() == ["gamma", "beta", "alpha"], sessions()
        call("session", "move", "beta", "--after", "alpha")
        assert sessions() == ["gamma", "alpha", "beta"]
        call("session", "rename", "gamma", "last")
        for label in ["editor", "logs"]:
            call("window", "new", label, "-s", "alpha", *cmd)
        call("window", "move", "logs", "-s", "alpha", "--before", "editor")
        assert order("alpha") == ["main", "logs", "editor"], order("alpha")
        call("window", "move", "1", "-s", "alpha", "--index", "99")
        assert order("alpha") == ["logs", "editor", "main"]
        call("window", "focus", "logs", "-s", "alpha")
        call("window", "focus", "prev", "--wrap", "-s", "alpha")
        assert get("window", "inspect", "-s", "alpha")["label"] == "main"
        call("window", "focus", "next", "--wrap", "-s", "alpha")
        moving = get("window", "inspect", "logs", "-s", "alpha")
        block = moving["focused_block_id"]
        pid = json.loads(call("block", "call", "process", "-b", block))["child"]["pid"]
        call("window", "move", "-s", "alpha", "logs", "--to", "beta",
             "--before", "main", "--focus")
        assert order("beta") == ["logs", "main"]
        assert order("alpha") == ["editor", "main"]
        assert get("window", "inspect", "-s", "beta")["window_id"] == moving["window_id"]
        assert json.loads(call("block", "call", "process", "-b", block))["child"]["pid"] == pid
        call("window", "rename", "logs", "console", "-s", "beta")
        call("block", "rename", block, "writer")
        call("block", "focus", "writer", "-s", "beta")
        call("block", "send", "-b", block, "kept-alive")
        call("block", "send-key", "-b", block, "enter")
        (test.home / "format.json").write_text('{"trim":true,"format":"text"}')
        for arg, data in [("@format.json", None), ("-", '{"trim":true}')]:
            output = call("block", "call", "-b", block, "format", arg, stdin=data)
            assert "kept-alive" in json.loads(output)["content"], output[:80]
        assert "kept-alive" in call("block", "capture", "-b", block, "--trim")
        assert get("block", "types")["creators"]
        call("session", "kill", "last", "beta")
        assert sessions() == ["alpha"]
        call("window", "close", "editor", "main", "-s", "alpha")
        print(exe.split("/")[-1], "→", server.split("/")[-1],
              "resource ordering, transfer, process continuity, method inputs and closure passed.")


if __name__ == "__main__":
    for cli, daemon in [(REX, REX), (SAURUS, SAURUS), (REX, SAURUS), (SAURUS, REX)]:
        exercise(cli, daemon)
