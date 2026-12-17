#!/usr/bin/env python3
"""Compare toolbar settings and actual PTY grids in fresh, isolated Mac windows."""

import argparse
import json
import plistlib
import subprocess
import time

from check_rex_desktop import desktop, lab_window, wait_for
from compare import endpoint, REX, SAURUS


def measure(reference, server, target=None):
    app = "Rex" if reference else "Saurus"
    label = app + (" on Rex Server" if server == REX else " on Saurus Server")
    samples = {}
    with endpoint(server) as lab:
        session = json.loads(lab("new", "Layout", "--json", "--shell=none", "--", "/bin/cat"))
        pane = session["initial_windows"][0]["block_ids"][0]
        sid = session["session_id"]
        lab("window", "new", "Split", "-s", sid, "--shell=none", "--", "/bin/cat")
        lab("split", "-s", sid, "--split", "right", "--shell=none", "--", "/bin/cat")
        windows = json.loads(lab("session", "inspect", sid, "--json"))["windows"]
        single, split = windows
        assert single["focused_block_id"] == pane
        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            _, dimensions = lab_window(lab.home, app)
            if target is not None:
                assert dimensions == target, (dimensions, target)
            print(app, "window size in points", dimensions, flush=True)
            info = lab.home / f"{app} Lab.app/Contents/Info.plist"
            domain = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
            assert domain.startswith("local.saurus.lab.")

            def position():
                data = plistlib.loads(subprocess.check_output(
                    ["/usr/bin/defaults", "export", domain, "-"], timeout=5))
                if reference:
                    if data.get("Workspace.tabStyle", "horizontal") == "horizontal":
                        return "above"
                    return data.get("Workspace.sidebarPosition", "left")
                return data.get("preferences", {}).get("interface.toolbar.layout", "above")

            def grid():
                result = []
                for block in panes:
                    size = json.loads(lab("block", "call", "size", "-b", block))
                    if size.get("owner") != client or not size.get("cell_width_px"):
                        return None
                    result.append((size["columns"], size["rows"]))
                return tuple(result)

            def record(name, expected, *action):
                if action:
                    lab("-C", client, "do", *action)
                wait_for(label + " " + name + " placement", lambda: position() == expected)
                # Allow the animated layout and the resize throttle to settle.
                time.sleep(.5)
                samples[name] = wait_for(label + " " + name + " size", grid)

            panes = [pane]
            wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            layout = "client.setting.interface.toolbar.layout"
            toggle = "client.tab_style.toggle"
            sidebar = "client.sidebar.toggle"

            def select(window):
                lab("-C", client, "do", "session.select", "session_id=" + sid, "window_id=" + window["window_id"])

            select(single)
            record("fresh", "above")
            try:
                lab("-C", client, "do", sidebar)
            except ValueError as exc:
                assert "isn't available here right now" in str(exc), exc
            else:
                raise AssertionError(f"{label} accepted a sidebar toggle with tabs above")
            for edge in ("left", "right", "above"):
                record("cycle " + edge, edge, layout)
            assert samples["cycle above"] == samples["fresh"]
            assert samples["cycle left"] == samples["cycle right"] != samples["fresh"]
            panes = [block["block_id"] for block in split["layers"][0]["blocks"]]
            assert len(panes) == 2
            select(split)
            record("split", "above")
            record("right", "right", layout, "value=right")
            record("collapsed", "right", sidebar)
            record("reopened", "right", sidebar)
            record("horizontal", "above", toggle)
            record("restored", "right", toggle)
            record("left", "left", layout, "value=left")
            assert samples["split"] == samples["horizontal"]
            assert samples["collapsed"] != samples["right"]
            assert samples["left"] == samples["right"] == samples["reopened"] == samples["restored"]
            density = "client.setting.interface.panes.density"
            record("compact split left", "left", density, "value=compact")
            record("compact split above", "above", layout, "value=above")
            panes = [pane]
            select(single)
            record("compact", "above")
            record("compact right", "right", layout, "value=right")
            record("compact left", "left", layout, "value=left")
            record("restore margins", "left", density, "value=comfortable")
            assert samples["compact left"] == samples["compact right"]
            assert samples["restore margins"] == samples["cycle left"]
            print(label, samples, flush=True)
    return samples, dimensions


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", action="store_true", help="exercise each app on both servers")
    args = parser.parse_args()
    pairs = [(REX, REX), (SAURUS, SAURUS)] if args.cross else [(REX, SAURUS)]
    for reference_server, server in pairs:
        baseline, dimensions = measure(True, reference_server)
        current, _ = measure(False, server, dimensions)
        assert current == baseline, (baseline, current)
        print(f"Matched {len(baseline)} toolbar and grid samples.", flush=True)
