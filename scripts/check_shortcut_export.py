"""Load the actual Swift recorder export into both disposable server profiles."""

import json
from pathlib import Path
import subprocess

from check_routes import run
from compare import endpoint, REX, ROOT, SAURUS

BASE = """rex.action{name="rexstack_files", title="Files", run=function(ctx,args)return args end}
rex.action{name="rexstack_monitor", title="Monitor", run=function()end}
rex.bind("ctrl+e", "rexstack_files")
rex.bind("cmd+p>e", "rexstack_files")
rex.bind("cmd+p>m", "rexstack_monitor")
"""


def check(exe):
    with endpoint(exe) as lab:
        export = lab.home / "export.lua"
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "shortcutEditLuaPrefixAndArguments"],
            cwd=ROOT, env=dict(lab.env, SAURUS_SHORTCUT_EXPORT=str(export)),
            check=True, timeout=75, stdout=subprocess.DEVNULL,
        )
        (lab.home / "init.lua").write_text(BASE + export.read_text())
        run(lab, "config", "reload")
        live = json.loads(run(lab, "keymap", "--json"))
        bindings = live["bindings"]
        if isinstance(bindings, list):
            bindings = {">".join(b["keys"]): b for b in bindings}
        assert {key: b["action"] for key, b in bindings.items() if b["action"]} == {
            "ctrl+e": "rexstack_files",
            "cmd+p>m": "rexstack_monitor",
            "ctrl+alt+f": "rexstack_files",
        }
        assert bindings["ctrl+alt+f"]["args"] == {
            "enabled": True, "file": 'two " words', "index": 1, "nested": {"order": [2, 3]},
        }
        for issue in live.get("diagnostics", []):
            # Rex build 2422 removes the sequence but reports it as unbound.
            assert issue["severity"] == "warning" and issue["key"] == "cmd+p e", issue
            print(Path(exe).name, issue["message"])
        print(Path(exe).name, "loaded the new key and arguments, kept both siblings and removed only the old sequence.")


if __name__ == "__main__":
    check(SAURUS)
    check(REX)
