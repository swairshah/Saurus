"""Compare the Rex and Saurus keymap commands using private servers and homes."""

import json
from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint


CONFIG = """rex.action{name="files",title="Files",run=function() end}
rex.mode("tools",{exclusive=true})
rex.bind("tools/g>f","files")
rex.bind("tools/g>p","pane.zoom")
rex.unbind("tools/right")
rex.unbind("tools/r>x")
rex.bind("cmd+p>e","files")
rex.bind("cmd+p>m","monitor")
rex.bind("ctrl+[KeyK]",function() return true end)
rex.bind("ctrl+g","client.mode.enter",{name="missing"})
rex.mode("empty")
rex.bind("cmd+t","files")
rex.bind("cmd+t","pane.zoom")
"""

REQUEST = {
    "actions": [{"name": "pane.zoom"}, {"name": "client.mode.enter"}],
    "server_actions": "configured",
    "defaults": [{"name": "base", "bindings": [
        {"keys": ["cmd+p"], "action": "pane.zoom"},
        {"keys": ["cmd+t"], "action": "pane.zoom"},
    ]}],
    "overrides": [{"name": "editor", "bindings": [
        {"mode": "tools", "keys": ["g"], "action": "files"},
        {"keys": ["command+t"], "action": "files"},
        {"keys": ["cmd+t"], "action": "files"},
        {"keys": ["cmd+t"], "action": "files", "args": None},
        {"keys": ["cmd+t"], "action": "files", "args": {"slot": 3}},
    ]}],
}


def check(server):
    with endpoint(server) as lab:
        def run(binary, *args, stdin="", status=0):
            command = [binary, "--autostart=false", "-S", lab.address, "keymap", *args]
            result = subprocess.run(command, cwd=lab.home, env=lab.env, input=stdin, text=True,
                                    timeout=8, capture_output=True)
            assert result.returncode == status, (args, result.stderr, result.stdout[:200])
            return result.stdout

        def compare(*args, stdin="", status=0):
            expected = run(REX, *args, stdin=stdin, status=status)
            actual = run(SAURUS, *args, stdin=stdin, status=status)
            if "--json" in args:
                expected, actual = json.loads(expected), json.loads(actual)
                assert actual == expected, (args, actual.keys(), expected.keys())
            else:
                assert actual == expected, (args, actual, expected)
            return actual

        compare()
        path = lab.home / "init.lua"
        path.write_text(CONFIG)
        lab("config", "reload")
        compare()
        plain = compare("--json")
        assert plain["bindings"][0]["action"] == "pane.zoom"  # same key as a plugin
        assert plain["config"]["path"] == str(path)
        data = json.dumps(REQUEST)
        request = lab.home / "client request.json"
        request.write_text(data)
        compare("--request", str(request))
        report = compare("--json", "--request", str(request))
        assert compare("--request", "-", "--json", stdin=data) == report
        assert report["bindings"][0]["args"] == {"slot": 3}
        assert report["modes"][1]["blocked"] == [["right"], ["r", "x"]]
        assert [row["name"] for row in report["actions"]] == ["files"]
        assert {"cmd+p", "g p", "ctrl+g", "cmd+t", "cmd+p m"} <= {
            issue.get("key") for issue in report["diagnostics"]
        }
        if server == SAURUS:
            raw = json.loads(run(SAURUS, "--raw-config"))
            assert raw["key_steps"] and raw["actions"]["files"]["title"] == "Files"
        for malformed in ("{", "{}{}", "[]"):
            assert not compare("--request", "-", stdin=malformed, status=1)
        assert not compare("extra", status=2)
        path.write_text(CONFIG + 'rex.bind("bad key", "files")\n')
        try:
            lab("config", "reload")
        except ValueError:
            pass  # The configuration report is still available.
        assert "error init.lua:" in compare(status=1)
        errors = compare("--json", status=1)["diagnostics"]
        assert any(issue["severity"] == "error" for issue in errors)
        print("Both keymap commands matched on", Path(server).name, "for text, JSON, layers and exit codes.")
        report.pop("config")  # Each server has an independent file, instance and generation.
        return report


if __name__ == "__main__":
    local = check(SAURUS)
    reference = check(REX)
    assert local == reference, (local, reference)
    print("Both servers returned the same binding stack, modes, Lua action and diagnostics.")
