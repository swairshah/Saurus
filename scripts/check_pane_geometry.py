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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also compare the installed Rex app")
    args = parser.parse_args()
    for target in (SAURUS, REX):
        if args.reference:
            check(target, True)
        check(target, False)
