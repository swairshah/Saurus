"""Compare label reset, whitespace and Unicode handling on private servers."""

import json
import subprocess
import sys
import time

from reverse import bridge
from pathlib import Path
import re

from compare import endpoint, REX, ROOT, SAURUS


def check(server):
    with endpoint(server) as call:
        call("new", "--shell=none", "--", "/bin/cat")
        sid = json.loads(call("ls", "--json"))["sessions"][0]["session_id"]

        def inspect():
            session = json.loads(call("session", "inspect", sid, "--json"))
            window = session["windows"][0]
            block = window["layers"][0]["blocks"][0]
            return {"session": session, "window": window, "block": block}

        initial = inspect()
        name = initial["session"]["label"]
        assert re.fullmatch("[a-z]+-[a-z]+", name), name
        assert initial["block"]["label"] == "shell"
        for kind, row in initial.items():
            key = kind + "_id"
            target = row[key]
            default = name if kind == "session" else kind.title() + " " + target[-8:]
            if kind == "window":
                assert row["label"] == default
            method = "session.set_" + ("" if kind == "session" else kind + "_") + "label"

            def rename(value):
                params = {"session_id": sid, key: target}
                if value is not None:
                    params["label"] = value
                call("api", "call", "-s", sid, method, json.dumps(params))

            rename("  \t editor  \n")
            assert inspect()[kind]["label"] == "editor"
            rename("🌿" * 128)
            for bad, message in [("🌿" * 129, "128 characters"), ("a\tb", "U+0009")]:
                try:
                    rename(bad)
                except ValueError as exc:
                    assert message in str(exc), exc
                else:
                    raise AssertionError(f"{kind} accepted invalid label")
                assert inspect()[kind]["label"] == "🌿" * 128
            for empty in ("", " \n ", None):
                rename("custom")
                rename(empty)
                assert inspect()[kind]["label"] == default
        print(f"{Path(server).name} passed session, window and pane label resets and validation.")


def check_title_owner(server):
    with endpoint(server) as lab:
        script = r"import sys; sys.stdout.write('\033]2;Review @ main\007'); sys.stdout.flush(); input()"
        lab("new", "--shell=none", "--", sys.executable, "-c", script)
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        for _ in range(60):
            title = json.loads(lab("block", "call", "title", "-b", bid))
            if title.get("title") == "Review @ main" and title.get("owner"):
                break
            time.sleep(.05)
        assert title.get("owner"), title
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Title lab")
            state = until(lambda m: m["type"] == "state")["state"]
            pane = state["sessions"][0]["windows"][0]["layers"][0]["blocks"][0]
            assert pane["title"] == "Review @ main"
            assert pane["title_owner"] == title["owner"], (pane["title_owner"], title["owner"])
        print(f"{Path(server).name} delivered the program title and reporting process to the desktop.")


def check_desktop(server):
    with endpoint(server) as call:
        call("new", "--shell=none", "--", "/bin/cat")
        session = json.loads(call("ls", "--json"))["sessions"][0]
        sid = session["session_id"]
        call("window", "new", "selected", "-s", sid, "--shell=none", "--", "/bin/cat")
        env = dict(call.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_TITLE_ADDRESS=call.address, SAURUS_TITLE_LAB="1")
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopTabTitles"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=60,
        )
        assert run.returncode == 0 and "desktopTabTitles() passed" in run.stdout, run.stdout[-1800:]
        current = json.loads(call("session", "inspect", sid, "--json"))
        assert session["label"] == current["label"]
        first, selected = current["windows"]
        assert current["active_window_id"] == selected["window_id"]
        assert selected["label"] == "selected"
        assert first["label"] == "Window " + first["window_id"][-8:]
        pane = first["layers"][0]["blocks"][0]
        assert pane["label"] == "Block " + pane["block_id"][-8:]
        print(f"{Path(server).name} restored desktop titles and kept the second tab focused.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
        check_title_owner(server)
        check_desktop(server)
