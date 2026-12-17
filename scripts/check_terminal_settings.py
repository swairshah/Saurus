#!/usr/bin/env python3
"""Compare Settings actions and live terminal metrics in two disposable Mac profiles."""

import argparse
import json
import plistlib
import subprocess
import time

from check_rex_desktop import desktop, wait_for
from compare import endpoint, REX, SAURUS


def samples(reference, server):
    name = "Rex" if reference else "Saurus"
    pairing = name + (" on Rex Server" if server == REX else " on Saurus Server")
    results = []
    with endpoint(server) as lab:
        session = json.loads(lab("new", "Settings", "--json", "--shell=none", "--", "/bin/cat"))
        block = session["initial_windows"][0]["block_ids"][0]
        with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
            info = lab.home / f"{name} Lab.app/Contents/Info.plist"
            domain = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
            assert domain.startswith("local.saurus.lab.")

            def preferences():
                # Query cfprefsd directly. Reading the plist from disk can lag by seconds.
                raw = subprocess.check_output(["/usr/bin/defaults", "export", domain, "-"], timeout=5)
                data = plistlib.loads(raw)
                if reference:
                    return (data.get("Workspace.terminalFontPointSize", 12),
                            data.get("Workspace.terminalCellHeightPercent", 0),
                            data.get("Workspace.terminalCursorBlinkIntervalMilliseconds", 500),
                            data.get("Workspace.terminalCursorBlinkUsesCustomInterval", False),
                            data.get("Workspace.cursorShader", "warp"),
                            data.get("Workspace.cursorShadersEnabled", False))
                options = data.get("preferences", {})
                return (data["fontSize"], float(options.get("terminal.typography.line_height", 0)),
                        int(options.get("terminal.cursor.interval", 500)),
                        options.get("terminal.cursor.blink") == "custom",
                        options.get("terminal.cursor.shader", "warp"),
                        options.get("terminal.cursor.shaders") == "true")

            def cell():
                size = json.loads(lab("block", "call", "size", "-b", block))
                if size.get("owner") and size.get("cell_width_px") and size.get("cell_height_px"):
                    return size["cell_width_px"], size["cell_height_px"]

            def record(action, arg=None, *, resize=False):
                lab("-C", client, "do", "client.setting.terminal." + action, *([arg] if arg else []))
                # client.perform returns before the new grid reaches the PTY.
                if resize:
                    previous = results[-1][-1]
                    wait_for(f"{pairing} resize after {action} {arg}",
                             lambda: (value := cell()) and value != previous)
                time.sleep(.15)
                results.append((action, arg, preferences(), wait_for("live metrics", cell)))

            wait_for("pane attached", cell)
            wait_for("action registration", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            record("cursor.shaders", "value=false")
            record("cursor.shader", "value=frozen")
            record("cursor.shaders")
            record("cursor.shader")
            for speed in ["off", "custom", "slow", "normal", "fast"]:
                record("cursor.blink", "value=" + speed)
            for arg in ["increase=1", "value=537", "decrease=2", "value=0", "value=9999", "reset=true"]:
                record("cursor.interval", arg)
            record("typography.size", "value=18.75", resize=True)
            record("typography.size", "increase=2", resize=True)
            record("typography.line_height", "value=17.5", resize=True)
            record("typography.line_height", "decrease=2")
            record("typography.line_height", "reset=true", resize=True)
            record("typography.size", "reset=true", resize=True)
            assert results[0][-1] == results[-1][-1]
            print(pairing, "cell sizes in pixels", [row[-1] for row in results[-7:]], flush=True)
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", action="store_true", help="exercise each app on both servers")
    args = parser.parse_args()
    rex = samples(True, REX)
    pairings = [(False, SAURUS)]
    if args.cross:
        pairings.extend([(False, REX), (True, SAURUS)])
    for reference, server in pairings:
        actual = samples(reference, server)
        assert len(rex) == len(actual)
        for before, after in zip(rex, actual):
            assert before == after, (before, after)
        print(f"Matched {len(rex)} settings actions, saved values and live grid measurements.", flush=True)
