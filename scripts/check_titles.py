"""Compare label reset, whitespace and Unicode handling on private servers."""

import json
from pathlib import Path
import re

from compare import endpoint, REX, SAURUS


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


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
