#!/usr/bin/env python3
"""Compare live padding, colored edges and header tints in hidden Mac windows.

Uses the same isolated lab capture and display requirements as check_tab_geometry.
Only the disposable app's window is captured, and no images are retained.
"""
import json
import sys
import time

from check_rex_desktop import desktop, lab_window, wait_for
from check_tab_geometry import capture
from compare import REX, endpoint


# Paint eight cells at each end of the first, second and last rows. A fully
# colored row also fills the top/bottom margin under Automatic.
PROGRAM = r"""
import os, signal, tty
tty.setraw(0)
mode = b"n"

def paint(*_):
    cols, rows = os.get_terminal_size(0)
    out = "\033[?25l\033[m\033[2J\033[H"
    if mode == b"o":
        out += "\033]11;rgb:11/49/42\a"
    elif mode == b"r":
        out += "\033]111\a"
    for row, color in [(1, 41), (2, 42), (rows, 45)]:
        out += f"\033[{row};1H\033[{color}m" + " " * (cols if mode == b"f" else 8)
        out += f"\033[{row};{cols - 7}H\033[{color + 60}m        \033[m"
    os.write(1, out.encode())

signal.signal(signal.SIGWINCH, paint)
paint()
while mode := os.read(0, 1):
    paint()
"""


def signature(image, row):
    scale = round(image.width / 1098)
    pixels = image.load()

    def pixel(x, y):
        return pixels[round(x * scale), round(y * scale)]

    def near(a, b):
        return max(abs(x - y) for x, y in zip(a, b)) < 5

    # Compare contiguous runs of the actual rendered palette, independent
    # of the display color profile and small differences in window materials.
    def extent(x, y, horizontal):
        color = pixel(x, y)
        assert not near(color, pixel(520, 175)), "Missing fixture cells"
        pos = round((x if horizontal else y) * scale)
        fixed = round((y if horizontal else x) * scale)

        def same(i):
            return near(color, pixels[i, fixed] if horizontal else pixels[fixed, i])

        lo, hi = pos, pos + 1
        while lo > 0 and same(lo - 1):
            lo -= 1
        while hi < (image.width if horizontal else image.height) and same(hi):
            hi += 1
        return lo / scale, hi / scale

    last = next((y for y in range(654, 695) if not near(pixel(54, y), pixel(520, 175))), None)
    assert last, "Missing last row"
    return (extent(54, row, True), extent(1030, row, True), extent(54, row, False),
            extent(54, last, False),
            near(pixel(520, 60), pixel(520, 175)), near(pixel(13, 155), pixel(520, 175)))


def measure(reference, target=None):
    name = "Rex" if reference else "Saurus"
    results = {}
    with endpoint(REX) as lab:
        session = json.loads(lab("new", "Edges", "--json", "--shell=none", "--",
                                 sys.executable, "-I", "-c", PROGRAM))
        block = session["initial_windows"][0]["block_ids"][0]
        sid = session["session_id"]
        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            _, dimensions = lab_window(lab.home, name)
            if target is not None:
                assert dimensions == target, (dimensions, target)
            print(name, "window size in points", dimensions, flush=True)
            lab("window", "new", "Standby", "-s", sid, "--shell=none", "--", "/bin/cat")
            slots = json.loads(lab("session", "inspect", sid, "--json"))["windows"]

            def select(index):
                lab("-C", client, "do", "session.select", "session_id=" + sid,
                    "window_id=" + slots[index]["window_id"])

            def size():
                grid = json.loads(lab("block", "call", "size", "-b", block))
                if grid.get("owner") == client and grid["columns"] > 100:
                    return grid["columns"], grid["rows"]

            def setting(key, value):
                lab("-C", client, "do", "client.setting.interface." + key, "value=" + value)

            def sample(label, mode="n", row=90):
                time.sleep(.3)
                # Check the live terminal before remounting the view. A
                # hidden Metal layer can retain its last frame until remount.
                before = wait_for(label, size)
                lab("send", "-b", block, mode)
                time.sleep(.12)
                select(1)
                time.sleep(.18)
                select(0)
                time.sleep(.45)

                def read():
                    try:
                        return signature(capture(lab.home, name), row)
                    except (AssertionError, ValueError):
                        return None

                result = wait_for(f"{name} {label} colors", read)
                assert before == size(), (name, label, before, size())
                results[label] = before, result
                print(name, label, *before, result, flush=True)

            select(0)
            wait_for("initial grid", size)
            sample("default")
            setting("panes.headers", "hidden")
            sample("default without header", row=60)
            setting("panes.headers", "always_show")
            sample("full row", "f")
            for mode in ("off", "always", "automatic"):
                setting("pane_padding.color", mode)
                sample(mode)
            setting("pane_padding.vertical", "24")
            setting("pane_padding.horizontal", "32")
            sample("wide")
            setting("pane_padding.color", "always")
            setting("panes.headers", "hidden")
            sample("hidden")
            setting("panes.headers", "always_show")
            sample("program background", "o")
            setting("pane_padding.program_background", "false")
            sample("exclude header", "o")
            setting("pane_padding.program_background", "true")
            setting("pane_padding.color", "off")
            sample("off with program background", "o")
            sample("reset", "r")
            # At zero padding a 708 pt window fits one more row than a
            # 707 pt one. At the upper limit 1099 pt fits an extra column.
            # Verify the exact grid against each window's actual size.
            for value, inset in (("0", 0), ("60", 48)):
                setting("pane_padding.vertical", value)
                setting("pane_padding.horizontal", value)
                time.sleep(.4)
                image = capture(lab.home, name)
                scale = round(image.width / 1098)
                grid = json.loads(lab("block", "call", "size", "-b", block))
                # 8 pt on each side, 46 pt tab strip, 36 pt pane header,
                # and a 2 pt gap above the first row.
                expected = ((image.width - scale * (16 + 2 * inset)) // grid["cell_width_px"],
                            (image.height - scale * (92 + inset)) // grid["cell_height_px"])
                actual = wait_for("live grid", size)
                assert actual == expected, (name, value, image.size, actual, expected)
                print(name, "limit", value, image.size, actual, flush=True)
    return results, dimensions


if __name__ == "__main__":
    reference, dimensions = measure(True)
    actual, _ = measure(False, dimensions)
    for key, expected in reference.items():
        assert expected == actual[key], (key, expected, actual[key])
    print(f"Matched {len(reference)} padding cases and verified both live grid limits.")
