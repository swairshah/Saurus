#!/usr/bin/env python3
"""Compare CLI key actions, Lua interception and direct input on private PTYs."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

from check_input import COLLECT
from compare import REX, SAURUS, endpoint
from reverse import bridge


def physical_keys():
    with endpoint(REX) as lab:
        schema = json.loads(lab("api", "describe", "client.key", "--json"))["input_schema"]
        codes = schema["properties"]["key"]["properties"]["key"]["enum"]
    # Positions which are themselves modifiers are not valid standalone bindings.
    return ["[" + "".join(part.capitalize() for part in code.split("_")) + "]"
            for code in codes if code != "unidentified"
            and not code.startswith(("control_", "shift_", "alt_", "meta_"))]


def exercise(cli, server, mode, positions):
    with endpoint(server) as lab:
        output = lab.home / "received"
        info = json.loads(lab("new", "keyboard", "--json", "--shell=none", "--",
                              sys.executable, "-c", COLLECT, str(output), mode))
        sid = info["session_id"]
        bid = info["initial_windows"][0]["block_ids"][0]
        for _ in range(200):
            if output.exists():
                break
            time.sleep(.01)
        assert output.exists()
        (lab.home / "init.lua").write_text("""
rex.bind("ctrl+g", function() return true end)
rex.bind("alt+[KeyY]", function() return true end)
rex.bind("ctrl+u", function() return false end)
rex.bind("cmd+p>e", function() return true end)
""")
        lab("config", "reload")
        prefix = ["-S", lab.address, "--autostart=false"]
        records = {}
        with bridge([SAURUS, *prefix], lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)

            def direct(parts):
                return send("block.method", session_id=sid, block_id=bid,
                            method="input", args={"parts": parts})

            def collect(label, start):
                # A marker lets us assert even a release or a consumed key
                # wrote zero bytes, without relying on a sleep after each key.
                marker = b"|boundary|"
                direct([dict(text=marker.decode())])
                for _ in range(200):
                    data = output.read_bytes()[start:]
                    if data.endswith(marker):
                        records[label] = data[:-len(marker)]
                        return
                    time.sleep(.01)
                raise AssertionError((label, data[-100:]))

            def keys(label, *args, error=False, target=("-b", bid), command=("send-key",)):
                start = output.stat().st_size
                result = subprocess.run([cli, *prefix, *command, *target, *args], cwd=lab.home,
                                        env=lab.env, capture_output=True, timeout=10)
                assert result.returncode == (2 if error else 0), (args, result.stderr[:300])
                collect(label, start)
                if error:
                    assert not records[label], (label, records[label])
                    records[label] = result.stderr.splitlines()[0]

            keys("bound", "ctrl+g")
            keys("physical binding", "alt+y")
            keys("declined", "ctrl+u")
            # Rex desktop supplies the prefix for a multi-stroke binding.
            # Standalone CLI events carry no such prefix.
            keys("separate strokes", "cmd+p", "e")
            for action in ("press", "repeat", "release"):
                keys(action, "--action", action, "shift+1", "ctrl+[KeyQ]", "numpad_enter")
                keys("bound " + action, "--action=" + action, "ctrl+g")
            keys("physical", "[Slash]", "[Digit1]", "shift+[KeyA]", "[Numpad4]",
                 "numpad_add", "alt+shift+a", "plus", ">", "shift+space", "f25")
            keys("separator", "a", "--", "-")
            keys("session", "b", target=("-s", "keyboard"))
            keys("block alias", "--action", "press", "a", "b", command=("block", "send-key"))
            keys("bad batch", "a", "[Nope]", error=True)
            keys("bad action", "--action", "both", "a", error=True)
            keys("empty action", "--action=", "a", error=True)
            start = output.stat().st_size
            parts = [dict(key=k) for k in ("ctrl+g", "alt+[KeyY]", "shift+1", "ctrl+[KeyQ]",
                                           "alt+shift+a", "numpad_add", "plus", "[Slash]")]
            count = direct(parts)["bytes_written"]
            collect("direct", start)
            assert len(records["direct"]) == count
            start = output.stat().st_size
            try:
                direct([dict(text="partial"), dict(key="ctrl+[Nope]")])
            except ValueError as error:
                records["rejection"] = str(error)
            else:
                raise AssertionError("invalid direct input accepted")
            collect("atomic", start)
            assert not records["atomic"]

            start = output.stat().st_size
            # Delimit each position so adjacent zero-byte events also compare correctly.
            parts = [part for key in positions for part in (dict(key=key), dict(text="|"))]
            count = direct(parts)["bytes_written"]
            collect("positions", start)
            assert len(records["positions"]) == count
            assert records["positions"].count(b"|") == len(positions)
            assert records["bound press"] == records["bound repeat"] == b""
            if mode == "plain":
                assert records["bound"] == records["physical binding"] == b""
                assert records["direct"].startswith(b"\x07\x1by")
                assert records["declined"] == b"\x15"
                assert records["separate strokes"] == b"e"
            else:
                assert records["release"] and records["press"] != records["repeat"]
                assert records["bound"] == records["bound release"] != b""
        return records


if __name__ == "__main__":
    positions = physical_keys()
    for mode in ("plain", "kitty"):
        reference = exercise(REX, REX, mode, positions)
        pairs = [(REX, SAURUS), (SAURUS, REX), (SAURUS, SAURUS)]
        if mode == "plain" and os.environ.get("SAURUS_PORTABLE"):
            pairs.append((SAURUS, os.environ["SAURUS_PORTABLE"]))
        for cli, server in pairs:
            actual = exercise(cli, server, mode, positions)
            for label, expected in reference.items():
                assert actual[label] == expected, (mode, label, actual[label], expected)
            print(f"{Path(cli).name} → {Path(server).name} matched {len(reference)} {mode} checks, including {len(positions)} keys.")
