#!/usr/bin/env python3
"""Compare terminal resize notifications and sidebar geometry in hidden Mac windows."""
import argparse
import json
import sys
import time

from check_rex_desktop import desktop, lab_window_frame, wait_for
from compare import REX, SAURUS, endpoint


# Observe the actual tty, including intermediate dimensions during animation.
PROBE = """
import os, signal, sys
log = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
def record(*_):
    cols, rows = os.get_terminal_size(0)
    os.write(log, f"{cols} {rows}\\n".encode())
signal.signal(signal.SIGWINCH, record)
record()
while True:
    signal.pause()
"""


def measure(reference, server, target=None):
    name = "Rex" if reference else "Saurus"
    results = {}
    with endpoint(server) as lab:
        trace = lab.home / "resize.log"
        session = json.loads(lab("new", "Resize", "--json", "--shell=none", "--",
                                 sys.executable, "-I", "-c", PROBE, str(trace)))
        block = session["initial_windows"][0]["block_ids"][0]
        with desktop(lab, reference, fresh=reference, test_actions=reference, window_size=target) as client:
            def frame():
                return lab_window_frame(lab.home, name)[1]

            def grid():
                size = json.loads(lab("block", "call", "size", "-b", block))
                if size.get("owner") == client and size.get("cell_width_px"):
                    return size["columns"], size["rows"]

            def events():
                return [tuple(map(int, line.split())) for line in trace.read_text().splitlines()]

            def act(key, *args):
                lab("-C", client, "do", key, *args)
                # Wait through the entire animation even if the grid stays constant.
                time.sleep(.5)

            setting = "client.setting.interface."
            wait_for("initial grid", grid)
            wait_for("actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
            act(setting + "toolbar.layout", "value=left")
            initial = frame()
            if target is not None:
                assert initial[2:] == target, (target, initial)
            assert initial[2] > 900, "Use a display wide enough for an unconstrained sidebar toggle"

            def cycle(side, fixed, compact=False):
                before = frame()
                start = grid()
                assert before == initial and events()[-1] == start, (before, initial, start)
                for show in (False, True):
                    index = len(events())
                    act("client.sidebar.toggle")
                    rect = frame()
                    current = grid()
                    changes = events()[index:]
                    phase = ("compact" if compact else "comfortable", side, fixed, show)
                    shrink = 0 if fixed or show else (240 if compact else 232)
                    x, y, width, height = before
                    expected = (x + (shrink if side == "right" else 0), y, width - shrink, height)
                    assert rect == expected, (name, phase, rect, expected)
                    if fixed and not show:
                        assert current[0] > start[0] and current[1] == start[1]
                    else:
                        assert current == start, (name, phase, start, current)
                    assert changes == ([current] if fixed else []), (name, phase, changes, current)
                    results[phase] = current, changes
                print(name, side, "fixed" if fixed else "resizing", "compact" if compact else "comfortable",
                      start, "passed", flush=True)

            cycle("left", True)
            act(setting + "window.window_width", "value=false")
            cycle("left", False)
            act(setting + "toolbar.layout", "value=right")
            cycle("right", False)
            act(setting + "panes.density", "value=compact")
            cycle("right", False, True)
            act(setting + "toolbar.layout", "value=left")
            cycle("left", False, True)
    return results, initial[2:]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", action="store_true", help="compare each client against both servers")
    pairs = [(REX, REX), (SAURUS, SAURUS)] if parser.parse_args().cross else [(REX, SAURUS)]
    for reference_server, server in pairs:
        baseline, size = measure(True, reference_server)
        actual, _ = measure(False, server, size)
        assert baseline == actual, (baseline, actual)
        print(f"Matched {len(actual)} toggle frames, grids and SIGWINCH sequences at {size}.")
