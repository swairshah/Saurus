#!/usr/bin/env python3
"""Compare rendered shortcut choices in two disposable Mac command palettes.

Requires scripts/build.sh, the installed Rex app, Pillow and PyObjC, Screen
Recording access, and a Retina display large enough for the full palette.
"""

import json
import time

import Quartz

from check_rex_desktop import desktop, lab_window, wait_for
from check_tab_geometry import capture
from check_title_geometry import ink
from compare import REX, SAURUS, endpoint


# Cover defaults, additional keys, physical positions, and two sequences of
# unequal length. Nothing is written to either user's shortcuts or config.
CONFIG = """
rex.unbind("cmd+t", "client.tab.new")
rex.bind("cmd+p>f", "client.tab.new")
rex.bind("ctrl+b>[KeyK]", "client.tab.rename")
rex.bind("ctrl+y>g", "session.rename")
rex.bind("ctrl+y>a>c", "session.rename")
rex.bind("ctrl+v", "session.new")
rex.bind("cmd+p>n", "session.new")
rex.bind("cmd+p>w", "client.window.new")
rex.bind("ctrl+w>f", "client.tab.close")
rex.bind("ctrl+w>p>g>e", "client.tab.close")
rex.bind("ctrl+[KeyL]", "session.refresh")
rex.bind("cmd+p>r", "session.refresh")
rex.bind("ctrl+e>a>b", "session.close")
rex.bind("ctrl+e>r>t>y", "session.close")
rex.bind("ctrl+q>t", "session.undo_close")
rex.bind("ctrl+g>h>j", "session.undo_close")
"""

# Palette labels survive even when a newer command or prefix gets the key.
CONFLICTS = """
rex.bind("cmd+t>a", "client.tab.new")
rex.bind("cmd+n", "session.refresh")
rex.bind("ctrl+x", "session.rename")
rex.bind("ctrl+x", "client.tab.rename")
rex.bind("ctrl+x>e", "session.switch")
rex.bind("ctrl+b>d", "session.close")
rex.bind("ctrl+b>d>j", "client.window.new")
rex.bind("ctrl+z", "client.tab.close")
rex.bind("ctrl+z>q", "session.undo_close")
"""


def sample(image, width):
    scale = image.width / width
    assert scale == 2, "Use a Retina display."
    center = width / 2
    labels = {}
    for index in (0, 1, 2, 4, 5, 6, 7, 11, 12, 13, 14):
        # Ignore disclosure arrows in rows that open another form.
        right = 140 if index in (0, 1, 2, 6) else 154
        y = 135 + index * 28
        rect = center + 28, y - 10, center + right, y + 10
        bounds = ink(image, scale, *rect)
        lo, hi = image.crop(tuple(round(n * scale) for n in rect)).convert("L").getextrema()
        labels[index] = (*bounds, hi - lo)
    field = image.getpixel((image.width // 2, 166))
    return labels, field


def measure(reference, target=None):
    name = "Rex" if reference else "Saurus"
    results = {}
    with endpoint(REX if reference else SAURUS) as lab:
        lab("new", "Shortcuts", "--shell=none", "--", "/bin/cat")
        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            _, size = lab_window(lab.home, name)
            assert target is None or size == target
            assert size[1] >= 600, "The window must fit all 15 rows."
            wait_for("registered actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            for case, config in (("additional", CONFIG), ("conflicting", CONFLICTS)):
                (lab.home / "init.lua").write_text(config)
                lab("config", "reload")
                for mode in ("light", "dark"):
                    lab("-C", client, "do", "client.appearance.switch_mode", "mode=" + mode)
                    time.sleep(.55)
                    lab("-C", client, "do", "client.palette.toggle")
                    time.sleep(.65)
                    results[case, mode] = sample(capture(lab.home, name), size[0])
                    lab("-C", client, "do", "client.palette.toggle")
    return results, size


if __name__ == "__main__":
    if not Quartz.CGPreflightScreenCaptureAccess():
        raise SystemExit("This comparison needs Screen Recording access.")
    expected, dimensions = measure(True)
    current, _ = measure(False, dimensions)
    for mode, (reference, field) in expected.items():
        actual, fill = current[mode]
        assert max(abs(a - b) for a, b in zip(field, fill)) <= 4, (mode, field, fill)
        for index, bounds in reference.items():
            measured = actual[index]
            detail = mode, index, bounds, measured
            assert max(abs(a - b) for a, b in zip(bounds[:4], measured[:4])) <= 1, detail
            assert abs(measured[4] / bounds[4] - 1) <= .05, detail
            assert abs(measured[5] - bounds[5]) <= 6, detail
        print(mode, "matched search fill and", len(actual), "shortcut labels within one point.")
