#!/usr/bin/env python3
"""Compare tab and pane labels in two hidden, disposable macOS windows.

Run after scripts/build.sh on a Retina display with PyObjC, Pillow and
Screen Recording access. The lab profiles own and remove all captures.
"""

import argparse
import json
from statistics import median
import time

import Quartz

from check_rex_desktop import desktop, lab_window, wait_for
from check_tab_geometry import capture
from compare import REX, endpoint


def ink(image, scale, left, top, right, bottom):
    """Return the visible bounds in points and contrast-normalized ink area."""
    region = image.crop(tuple(round(n * scale) for n in (left, top, right, bottom))).convert("L")
    gray = region.tobytes()
    background = median(gray)
    delta = [abs(value - background) for value in gray]
    contrast = max(delta)
    assert contrast > 25, (left, top, contrast)
    hits = [i for i, value in enumerate(delta) if value > max(14, contrast * 0.15)]
    x = [i % region.width for i in hits]
    y = [i // region.width for i in hits]
    area = sum(delta[i] for i in hits) / contrast / scale**2
    return (left + min(x) / scale, top + min(y) / scale,
            (max(x) - min(x) + 1) / scale, (max(y) - min(y) + 1) / scale, round(area, 1))


def measure(reference, mode, target=None):
    app = "Rex" if reference else "Saurus"
    result = {}
    with endpoint(REX) as lab:
        session = json.loads(lab("new", "Titles", "--json", "-c", "/private/tmp",
                                 "--shell=none", "--", "/bin/cat"))
        sid = session["session_id"]
        window = session["initial_windows"][0]
        pane = window["block_ids"][0]

        def rename(kind, identifier):
            lab("api", "call", f"session.set_{kind}_label", json.dumps({
                "session_id": sid, f"{kind}_id": identifier, "label": "Builder Mac 08"}))

        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            _, size = lab_window(lab.home, app)
            width, _ = size
            assert target is None or size == target

            def action(command, argument):
                lab("-C", client, "do", command, argument)

            def snapshot():
                time.sleep(.65)
                image = capture(lab.home, app)
                scale = image.width / width
                assert scale == 2, "Run the comparison on a Retina display."
                return lambda *rect: ink(image, scale, *rect)

            wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            action("client.appearance.switch_mode", "mode=" + mode)
            original = snapshot()
            result["program"] = original(175, 12, 320, 34)
            result["path"] = original(36, 53, 180, 74)
            rename("block", pane)
            renamed = snapshot()
            assert renamed(175, 12, 320, 34)[:4] == result["program"][:4], "Pane rename changed tab"
            result["pane"] = renamed(36, 53, 180, 74)
            assert result["pane"][:4] != result["path"][:4], "Pane rename did not take effect"
            rename("window", window["window_id"])
            density = "client.setting.interface.panes.density"
            layout = "client.setting.interface.toolbar.layout"
            for position, density_value, tab, glyph_x, header_y, button_x in [
                ("above", "comfortable", (175, 12, 320, 34), 27, 64, 122),
                ("above", "compact", (164, 10, 312, 30), 20, 56, 113),
                ("left", "compact", (41, 67, 159, 92), 260, 19, 113),
                ("left", "comfortable", (43, 78, 159, 104), 259, 25, 122),
            ]:
                action(layout, "value=" + position)
                action(density, "value=" + density_value)
                sample = snapshot()
                key = position + "/" + density_value
                result[key + "/tab"] = sample(*tab)
                result[key + "/glyph"] = sample(glyph_x - 9, header_y - 10, glyph_x + 9, header_y + 10)
                result[key + "/title"] = sample(glyph_x + 9, header_y - 10, glyph_x + 110, header_y + 10)
                x = width - button_x
                result[key + "/split"] = sample(x - 11, header_y - 10, x + 11, header_y + 10)

            action(layout, "value=above")
            for count in (2, 3):
                lab("split", "-s", sid, "--split", "right", "--shell=none", "--", "/bin/cat")
                lab("focus", pane)
                time.sleep(.5)  # Allow the server's program and focus updates to settle.
                action(density, "value=compact")
                result[f"{count} panes"] = snapshot()(168 if count == 2 else 174, 10, 320, 30)
                action(density, "value=comfortable")
    print(app, mode, len(result), "measurements", size, flush=True)
    return result, size


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("dark", "light"), default="light")
    args = parser.parse_args()
    if not Quartz.CGPreflightScreenCaptureAccess():
        raise SystemExit("This optional comparison needs Screen Recording access.")
    expected, dimensions = measure(True, args.mode)
    actual, _ = measure(False, args.mode, dimensions)
    for key, bounds in expected.items():
        measured = actual[key]
        assert all(abs(a - b) <= 1 for a, b in zip(measured[:4], bounds[:4])), (key, measured, bounds)
        assert abs(measured[4] / bounds[4] - 1) < .08, (key, measured, bounds)
    print("Matched title positions and dimensions within one point and ink area within 8%.")
