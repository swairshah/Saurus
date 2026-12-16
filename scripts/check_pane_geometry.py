"""Compare pane actions in isolated Mac clients on both server implementations."""
import argparse
import json
from pathlib import Path
import time

from check_rex_desktop import desktop, wait_for
from compare import endpoint, REX, SAURUS
from reverse import bridge


def check(server, reference):
    label = ("Rex" if reference else "Saurus") + ".app on " + Path(server).name
    with endpoint(server) as lab, bridge(
            [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (api, until):
        shell = ("--shell=none", "--json", "--", "/bin/cat")
        created = json.loads(lab("new", "geometry", *shell))
        sid = created["session_id"]
        first = created["initial_windows"][0]["block_ids"][0]
        api("session.attach", session_id=sid)

        def split(source):
            return json.loads(lab("split", "-b", source, "--split", "right", *shell))["block_ids"][0]

        def view():
            return json.loads(lab("session", "inspect", sid, "--json"))["windows"][0]

        middle = split(first)
        last = split(middle)
        api("session.focus_block", session_id=sid, block_id=middle)
        with desktop(lab, reference) as client:
            def action(name, *, unavailable=False, **args):
                request = api.start("client.perform", client_id=client, action=name, args=args)
                reply = until(lambda m: m.get("type") == "response" and m.get("id") == request)
                if unavailable:
                    assert reply.get("error", {}).get("code") == "not_supported", (name, reply)
                else:
                    assert reply.get("payload", {}).get("performed_by") == client, (name, reply)

            wait_for("client actions", lambda: "pane.resize" in lab("-C", client, "actions", "--json"))
            action("session.select", session_id=sid)
            time.sleep(.45)
            action("pane.send_key", key="a")
            wait_for("selected pane", lambda: lab("capture", "-b", middle, "--trim").strip() == "a")

            def ratios():
                root = view()["layers"][0]["layout"]["split"]
                return round(root["ratio"], 5), round(root["after"]["split"]["ratio"], 5)

            a, b = ratios()
            action("pane.resize", direction="right", amount=4)
            wait_for("inner divider", lambda: ratios() == (a, round(b + .04, 5)))
            action("pane.resize", direction="left", amount=3)
            wait_for("outer divider", lambda: ratios() == (round(a - .03, 5), round(b + .04, 5)))
            action("pane.resize", direction="up", unavailable=True)
            action("pane.zoom")
            wait_for("zoom", lambda: view().get("zoomed_block_id") == middle)
            action("pane.resize", direction="right", unavailable=True)
            action("pane.zoom")
            wait_for("restore", lambda: not view().get("zoomed_block_id"))
            assert view()["focused_block_id"] == middle
            assert all(not lab("capture", "-b", block, "--trim").strip() for block in (first, last))
            print(label, "picked both adjacent dividers and rejected unavailable resizes.", flush=True)

            def pid():
                return json.loads(lab("block", "call", "process", "-b", middle))["child"]["pid"]

            def bounds(count):
                layers = [layer for layer in view()["layers"] if layer["kind"] == "floating"]
                return layers[-1]["bounds"] if len(layers) == count else None

            def at(x):
                current = bounds(1)
                return current and abs(current[0] - x) < .00001

            original = pid()

            # Keep a real PTY in each layer to catch a server that reports
            # the right zoom IDs while the desktop shows a different layout.
            def columns(pane):
                size = api("block.method", session_id=sid, block_id=pane, method="size", args={})
                return size["columns"] if size.get("desired") else 0

            layer = api("session.float_block", session_id=sid, block_id=last, bounds=[.2, .1, .4, .6])
            api("session.resize_pane", session_id=sid, before_block_id=first, after_block_id=middle,
                direction="horizontal", ratio=.5)
            api("session.focus_block", session_id=sid, block_id=middle)
            wait_for("tile widths", lambda: columns(first) > 0 and abs(columns(first) - columns(middle)) <= 1)
            half = columns(middle)
            wait_for("float width", lambda: half * .65 < columns(last) < half)
            action("pane.zoom")
            wait_for("maximized tile", lambda: columns(middle) > 1.8 * half)
            full = columns(middle)
            api("session.focus_block", session_id=sid, block_id=last)
            api("session.resize_layer", session_id=sid, layer_id=layer["layer_id"], bounds=[.2, .1, .6, .6])
            wait_for("resized floating terminal", lambda: half < columns(last) < full)
            assert columns(middle) == full
            action("pane.zoom")
            wait_for("maximized floating terminal", lambda: abs(columns(last) - full) <= 1)
            assert columns(middle) == full
            api("session.focus_block", session_id=sid, block_id=middle)
            wait_for("restored floating width", lambda: half < columns(last) < full)
            assert columns(middle) == full
            action("pane.zoom")
            wait_for("restored split width", lambda: columns(middle) == half)
            assert not view().get("tiled_zoomed_block_id")
            print(label, "preserved the maximized tile underneath a resizable floating terminal.", flush=True)
            api("block.close", session_id=sid, block_id=last)
            time.sleep(.25)
            action("pane.float")
            x, y, w, h = wait_for("floating on right", lambda: bounds(1))
            assert .48 < w < .5 and abs(x + w - 1) < .00001, (x, y, w, h)
            assert round(y, 5) == .2 and round(h, 5) == .6
            action("pane.move.right", unavailable=True)
            action("pane.resize", direction="left", unavailable=True)
            action("pane.move", direction="left")
            wait_for("move left", lambda: at(x - .1))
            action("pane.move.right")
            wait_for("move right", lambda: at(x))
            for _ in range(6):
                action("pane.move.left")
                x = max(0, x - .1)
                wait_for("move toward left edge", lambda: at(x))
            action("pane.move.left", unavailable=True)
            action("pane.float")
            wait_for("docked", lambda: len(view()["layers"]) == 1)
            window = view()
            root = window["layers"][0]["layout"]["split"]
            assert root["direction"] == "horizontal" and root["before"]["block_id"] == middle, root
            assert root["after"]["block_id"] == first and window["focused_block_id"] == middle
            assert original == pid() and lab("capture", "-b", middle, "--trim").strip() == "a"
            print(label, "floated, moved and docked the same focused terminal on the opposite side.", flush=True)

            api("block.close", session_id=sid, block_id=first)
            time.sleep(.2)
            action("pane.float", unavailable=True)
            action("pane.minimize_floating", unavailable=True)
            action("pane.minimize_all_floating", unavailable=True)
            action("pane.new_floating")
            initial = wait_for("first new window", lambda: bounds(1))
            assert [round(v, 5) for v in initial] == [.225, .2, .55, .6], initial
            back = view()["focused_block_id"]
            action("pane.new_floating")
            second = wait_for("second new window", lambda: bounds(2))
            assert second[0] > initial[0] and second[1] > initial[1], (initial, second)
            assert second[2:] == initial[2:] and original == pid()
            print(label, "kept the final tile in place and cascaded two new floating terminals.", flush=True)
            front = view()["focused_block_id"]
            assert len({middle, back, front}) == 3

            def toggle(name, focus, hidden):
                def matches():
                    window = view()
                    minimized = {b["block_id"] for layer in window["layers"]
                                 if layer.get("state") == "minimized" for b in layer["blocks"]}
                    return window["focused_block_id"] == focus and minimized == hidden

                action(name)
                wait_for(name + " focus and visibility", matches)
                if focus != middle:
                    wait_for("focused window on top", lambda:
                             view()["layers"][-1]["blocks"][0]["block_id"] == focus)
                time.sleep(.12)

            one, all_windows = "pane.minimize_floating", "pane.minimize_all_floating"
            toggle(one, back, {front})
            toggle(one, front, set())
            toggle(all_windows, middle, {front, back})
            toggle(one, front, {back})
            toggle(all_windows, middle, {front, back})
            toggle(all_windows, front, set())
            assert original == pid() and lab("capture", "-b", middle, "--trim").strip() == "a"
            print(label, "restored the last minimized window and toggled the group with focus intact.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also compare the installed Rex app")
    args = parser.parse_args()
    for target in (SAURUS, REX):
        if args.reference:
            check(target, True)
        check(target, False)
