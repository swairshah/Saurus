"""Compare the Mac Send Key action in isolated Rex and Saurus desktops."""
from pathlib import Path
import sys

from check_action_context import actions
from check_input import COLLECT
from check_rex_desktop import wait_for
from compare import REX, SAURUS, endpoint


# No shell interprets the input. The Lua handlers include a consumed
# logical binding, a physical binding, and a key that falls through.
BINDINGS = """
rex.bind("ctrl+g", function() return true end)
rex.bind("alt+[KeyY]", function() return true end)
rex.bind("ctrl+u", function() return false end)
"""
KEYS = (
    "ctrl+g", "ctrl+u", "alt+y", "ctrl+shift+x", "shift+v", "cmd+p", "alt+left",
    "shift+tab", "command+z", "cmd+space", "ctrl+plus", "+", "ctrl+ +", "ctrl+>",
    "1", "shift+1", "ctrl+shift+/", "bracketleft", "bracketright", " [KeyP] ",
    "alt+[KeyC]", "[Digit1]", "[ArrowLeft]", "[Numpad1]", "[Space]", "f13",
    "F25", "page_up", "enter", "backspace", "escape", "shift+alt+g", "a+ctrl",
    "ctrl+alt+shift+cmd+p", "shift+space", "ctrl+enter", "ctrl+backspace",
)
INVALID = ("", " ", "?", "return", "arrow_up", "shift+", "ctrl+a>b", "[bad]", "π", "abc", "a b")


def exercise(reference, server, mode):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text(BINDINGS)
        lab("config", "reload")
        output = lab.home / "received"
        lab("new", "Keys", "--shell=none", "--", sys.executable, "-I", "-c", COLLECT, str(output), mode)
        wait_for("raw terminal", output.exists)
        with actions(lab, reference) as perform:
            # The final key confirms delivery even when the preceding event
            # was consumed by Lua or emitted zero bytes on this terminal.
            marker = b"z" if mode == "plain" else b"\x1b[122;;122u\x1b[122;1:3u"
            records = {}
            for key in (*KEYS, *INVALID):
                start = output.stat().st_size
                perform("pane.send_key", key not in INVALID, key=key)
                perform("pane.send_key", key="z")
                wait_for(f"marker after {key!r}", lambda: output.read_bytes()[start:].endswith(marker))
                records[key] = output.read_bytes()[start:-len(marker)]
            assert not any(records[k] for k in INVALID), records
            if mode == "plain":
                assert records["ctrl+g"] == records["alt+y"] == b""
                assert records["ctrl+u"] == b"\x15" and records["ctrl+shift+x"] == b"\x18"
            return records


if __name__ == "__main__":
    for mode in ("plain", "kitty"):
        expected = exercise(True, REX, mode)
        for reference, server in [(False, REX), (False, SAURUS), (True, SAURUS)]:
            actual = exercise(reference, server, mode)
            for key, data in expected.items():
                assert actual[key] == data, (mode, key, actual[key], data)
            print("Rex" if reference else "Saurus", "on", Path(server).name,
                  "matched", len(actual), mode, "key results.", flush=True)
