#!/usr/bin/env python3
"""Measure cold-launch tab and sidebar geometry in two hidden desktop copies.

Requires the packaged app, PyObjC, Pillow and existing Screen Recording access.
Captures only the window belonging to the disposable lab bundle. Images are
removed with the temporary profile. Run on a display that fits 1098 x 707 pt.
"""

import json
from pathlib import Path
import plistlib
import subprocess
import time

import AppKit
import Quartz
from PIL import Image

from check_rex_desktop import desktop, wait_for
from compare import REX, endpoint


def capture(home, name):
    # Never fall back to a desktop-wide capture or match a window by title.
    app = home / f"{name} Lab.app"
    ident = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
    if not ident.startswith("local.saurus.lab."):
        raise RuntimeError("Expected a disposable bundle")
    instance, = AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(ident)
    if not instance.isHidden() or Path(instance.bundleURL().path()).resolve() != app.resolve():
        raise RuntimeError("Expected a hidden copy in the lab profile")
    pid = instance.processIdentifier()

    def ready_window():
        windows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, 0)
        # The initial screen fraction can round up by one point in AppKit.
        matches = [w for w in windows if w["kCGWindowOwnerPID"] == pid and
                   w["kCGWindowBounds"]["Width"] in (1098, 1099) and
                   w["kCGWindowBounds"]["Height"] in (707, 708)]
        if len(matches) == 1:
            return matches[0]

    window = wait_for(f"{name} lab window at 1098 × 707 pt", ready_window)
    if instance.isTerminated() or not instance.isHidden():
        raise RuntimeError("Lab app changed while waiting for the window")
    number = int(window["kCGWindowNumber"])
    if number <= 0:
        raise RuntimeError("Missing lab window")
    path = home / "workspace.png"
    subprocess.run(["/usr/sbin/screencapture", "-x", "-o", "-l", str(number), str(path)],
                   check=True, timeout=15)
    with Image.open(path) as image:
        return image.convert("RGB")


def span(image, *, x=None, y=None, start, end):
    """Find the first continuous foreground run on the default dark strip."""
    scale = round(image.width / 1098)
    pixels = image.load()
    threshold = pixels[round(110 * scale), round(6 * scale)][0] + 4
    start_pixel = None
    for pos in range(round(start * scale), round(end * scale)):
        point = (pos, round(y * scale)) if x is None else (round(x * scale), pos)
        if pixels[point][0] >= threshold:
            if start_pixel is None:
                start_pixel = pos
        elif start_pixel is not None:
            return start_pixel / scale, pos / scale
    raise AssertionError(f"No complete foreground span at {x=}, {y=}")


def measure(reference):
    name = "Rex" if reference else "Saurus"
    result = {}
    with endpoint(REX) as lab:
        session = json.loads(lab("new", "Tabs", "--json", "--shell=none", "--", "/bin/cat"))
        sid = session["session_id"]
        first = session["initial_windows"][0]
        with desktop(lab, reference, fresh=reference, test_actions=reference) as client:
            def action(command, *args):
                lab("-C", client, "do", command, *args)

            def snapshot():
                # Let the layout settle before sampling the window server.
                time.sleep(.5)
                return capture(lab.home, name)

            def select_first():
                action("session.select", "session_id=" + sid, "window_id=" + first["window_id"])

            layout = "client.setting.interface.toolbar.layout"
            fill = "client.setting.interface.tab_behavior.fill"
            wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            action("client.appearance.switch_mode", "mode=dark")
            image = snapshot()
            result["close-x"] = span(image, y=23, start=8, end=35)
            result["close-y"] = span(image, x=23, start=8, end=35)
            result["single"] = span(image, y=23, start=130, end=990)

            density = "client.setting.interface.panes.density"
            action(density, "value=compact")
            image = snapshot()
            result["compact-close-x"] = span(image, y=20, start=8, end=35)
            result["compact-close-y"] = span(image, x=20, start=8, end=35)
            result["compact-tab-x"] = span(image, y=20, start=124, end=990)
            result["compact-tab-y"] = span(image, x=192, start=0, end=41)
            action(layout, "value=left")
            image = snapshot()
            result["compact-sidebar-close"] = span(image, x=19, start=7, end=34)
            result["compact-sidebar-row"] = span(image, x=185, start=59, end=113)
            action(layout, "value=above")
            action(density, "value=comfortable")
            snapshot()

            for i in range(2, 15):
                lab("window", "new", f"T{i}", "-s", sid, "--shell=none", "--", "/bin/cat")
                if i not in (3, 4, 13, 14):
                    continue
                select_first()
                # Reopen the strip so that hidden-window animations from the
                # previous number of tabs cannot leave a stale selection.
                action(layout, "value=left")
                if i == 3:
                    for size in (None, 13, 14, 15):
                        if size:
                            action("client.setting.interface.window.sidebar_text_size", f"value={size}")
                        result[f"sidebar-{size or 'default'}"] = span(snapshot(), x=185, start=70, end=120)
                action(layout, "value=above")
                result[f"tabs-{i}"] = span(snapshot(), y=23, start=130, end=990)
                if i == 3:
                    action(fill, "value=true")
                    action(layout, "value=left")
                    action(layout, "value=above")
                    result["fill"] = span(snapshot(), y=23, start=130, end=990)
                    action(fill, "value=false")
    print(name, result, flush=True)
    return result


if __name__ == "__main__":
    if not Quartz.CGPreflightScreenCaptureAccess():
        raise SystemExit("This optional comparison needs Screen Recording access.")
    expected = measure(True)
    actual = measure(False)
    for key, bounds in expected.items():
        assert all(abs(a - b) <= 1 for a, b in zip(actual[key], bounds)), (key, actual[key], bounds)
    print(f"Matched {len(expected)} window measurements within one point.")
