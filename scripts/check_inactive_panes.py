#!/usr/bin/env python3
"""Compare two panes in disposable, hidden Mac profiles. See check_tab_geometry."""

import json
import plistlib
import subprocess
import sys
import time

from check_pane_padding import PROGRAM
from check_rex_desktop import desktop, lab_window, wait_for
from check_tab_geometry import capture
from compare import REX, endpoint


def measure(reference, target=None):
    name = "Rex" if reference else "Saurus"
    results = {}
    with endpoint(REX) as lab:
        command = ["--shell=none", "--", sys.executable, "-I", "-c", PROGRAM]
        session = json.loads(lab("new", "Parts", "--json", *command))
        sid = session["session_id"]
        lab("split", "-s", sid, "--split", "right", *command)
        tab = json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]
        blocks = [b["block_id"] for b in tab["layers"][0]["blocks"]]
        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            _, dimensions = lab_window(lab.home, name)
            assert not target or dimensions == target
            info = lab.home / f"{name} Lab.app/Contents/Info.plist"
            domain = plistlib.loads(info.read_bytes())["CFBundleIdentifier"]
            assert domain.startswith("local.saurus.lab.")
            lab("window", "new", "Standby", "-s", sid, "--shell=none", "--", "/bin/cat")
            tabs = json.loads(lab("session", "inspect", sid, "--json"))["windows"]

            def select(index):
                lab("-C", client, "do", "session.select", "session_id=" + sid,
                    "window_id=" + tabs[index]["window_id"])

            def action(key, args):
                lab("-C", client, "do", "client.setting.interface." + key, args)

            def value(key):
                raw = subprocess.check_output(["defaults", "export", domain, "-"], timeout=5)
                prefs = plistlib.loads(raw)
                if reference:
                    return round(100 * prefs.get("Workspace.inactivePane" + key.title() + "Opacity", .7), 4)
                return float(prefs["preferences"].get("interface.inactive_panes." + key + "_opacity", 70))

            def sample(label, mode="n"):
                # Force the hidden Metal views to present the updated fixture.
                for block in blocks:
                    lab("send", "-b", block, mode)
                time.sleep(.1)
                select(1)
                time.sleep(.16)
                select(0)
                time.sleep(.46)
                image = capture(lab.home, name)
                scale = image.width // dimensions[0]

                def pixel(x, y):
                    return image.getpixel((int(x * scale), y * scale))

                center = dimensions[0] / 2
                row = 85
                colors = [pixel(x, row) for x in [40, center - 34, center + 34, 160]]
                assert max(colors[2]) - min(colors[2]) > 40, (name, label, colors)
                results[label] = (value("content"), value("surface")), colors
                print(name, label, *results[label], flush=True)

            def attached(block):
                return json.loads(lab("block", "call", "size", "-b", block)).get("owner") == client

            select(0)
            wait_for("initial grid", lambda: all(attached(b) for b in blocks))
            lab("-C", client, "do", "client.appearance.switch_mode", "mode=dark")
            action("panes.density", "value=compact")
            time.sleep(.35)
            sample("default")
            for key, arg in [
                ("content", "increase=1"), ("surface", "decrease=2"), ("content", "value=100"),
                ("surface", "value=0"), ("content", "value=17.3"), ("content", "value=0"),
                ("surface", "value=100"), ("content", "reset=true"), ("surface", "reset=true"),
            ]:
                action("inactive_panes." + key + "_opacity", arg)
                sample(key + " " + arg)
            lab("-C", client, "do", "client.appearance.switch_mode", "mode=light")
            time.sleep(.4)
            sample("light")
            action("inactive_panes.surface_opacity", "value=0")
            sample("transparent")
            sample("program background", "o")
            sample("reset background", "r")
            assert results["transparent"] == results["reset background"]
            assert results["transparent"][1][-1] != results["light"][1][-1]
            assert results["transparent"][1][-1] != results["program background"][1][-1]
    return results, dimensions


if __name__ == "__main__":
    reference, dimensions = measure(True)
    actual, _ = measure(False, dimensions)
    for key, (settings, colors) in reference.items():
        values, measured = actual[key]
        assert values == settings, (key, values, settings)
        for before, after in zip(colors, measured):
            assert max(abs(a - b) for a, b in zip(before, after)) <= 3, (key, before, after)
    print(f"Matched {len(reference)} pairs of opacity settings and live pane samples.")
