"""Compare split geometry reported by both servers with disposable Mac clients."""
import argparse
import json
from pathlib import Path
import subprocess
import time

from check_rex_desktop import desktop, wait_for
from compare import REX, SAURUS, endpoint


def dividers(node):
    split = node.get("split")
    if not split:
        return []
    direction = split["direction"][0]
    return [(direction, round(split["ratio"], 6))] + dividers(split["before"]) + dividers(split["after"])


def check(server, reference):
    label = ("Rex" if reference else "Saurus") + ".app on " + Path(server).name
    with endpoint(server) as lab:
        shell = ("--json", "--shell=none", "--", "/bin/cat")
        lab("new", "initial", *shell)
        first = json.loads(lab("new", "work", *shell))
        other = json.loads(lab("new", "elsewhere", *shell))
        sid = first["session_id"]
        a = first["initial_windows"][0]["block_ids"][0]
        other_block = other["initial_windows"][0]["block_ids"][0]
        prefix = "rex://session/" if reference else "saurus://session/"
        app = lab.home / ("Rex Lab.app" if reference else "Saurus Lab.app")

        def split(anchor, where="right", percent=50):
            return json.loads(lab("split", "-b", anchor, "--split", where, "--ratio",
                                  str(percent), *shell))["block_ids"][0]

        def close(block):
            lab("api", "call", "block.close", json.dumps(dict(session_id=sid, block_id=block)))

        def sized(block):
            return json.loads(lab("block", "call", "size", "-b", block)).get("desired")

        def visit(session, block):
            subprocess.run(["/usr/bin/open", "-gj", "-a", app, prefix + session], check=True, timeout=5)
            wait_for(label + " did not select session", lambda: sized(block))
            time.sleep(.3)

        def expect(*ratios):
            expected = [(v[0], round(v[1], 6)) if isinstance(v, tuple) else ("h", round(v, 6))
                        for v in ratios]
            deadline = time.monotonic() + 6
            since = None
            while True:
                data = json.loads(lab("session", "inspect", sid, "--json"))
                layout = data["windows"][0]["layers"][0]["layout"]
                current = dividers(layout)
                now = time.monotonic()
                if current == expected:
                    if since is None:
                        since = now
                    elif now - since > .24:
                        return
                else:
                    since = None
                if now > deadline:
                    raise AssertionError((label, expected, current))
                time.sleep(.07)

        with desktop(lab, reference, fresh=reference) as client:
            # Rex can briefly own a terminal before showing Onboarding in a
            # fresh profile. Select the session after launch and check its grid.
            time.sleep(.8)
            visit(sid, a)
            b = split(a, percent=30)
            expect(.5)
            c = split(b)
            expect(1/3, .5)
            d = split(c, "below")
            expect(1/3, .5, ("v", .5))
            e = split(d)
            expect(1/3, .5, ("v", .5), .5)
            f = split(e)
            expect(1/3, .5, ("v", .5), 1/3, .5)
            close(f)
            expect(1/3, .5, ("v", .5), .5)
            close(e)
            close(d)
            expect(1/3, .5)
            lab("api", "call", "session.resize_pane", json.dumps(dict(
                session_id=sid, before_block_id=b, after_block_id=c, direction="horizontal", ratio=.65)))
            expect(1/3, .65)
            d = split(c)
            expect(1/4, .65, .5)
            close(d)
            expect(1/3, .65)
            close(c)
            expect(.5)
            c = split(b)
            expect(1/3, .5)
            print(label, "balanced mixed rows and columns, closes and manual dividers.", flush=True)

            visit(other["session_id"], other_block)
            d = split(c)
            expect(1/3, .5, .5)
            visit(sid, a)
            expect(1/3, .5, .5)
            close(d)
            expect(1/3, .5)
            close(c)
            expect(.5)
            print(label, "kept inactive and restored layouts.", flush=True)

            if not reference:
                def action(name, *args):
                    lab("-C", client, "do", name, *args)
                    time.sleep(.2)

                toggle = "client.setting.interface.splits_focus.autobalance"
                action(toggle, "value=false")
                c = split(b, percent=20)
                expect(.5, .8)
                action("pane.balance")
                expect(1/3, .5)
                action(toggle, "value=true")
                action("pane.resize", "direction=right", "amount=12")
                expect(1/3, .62)
                d = split(c)
                expect(1/4, .62, .5)
                action("pane.balance")
                expect(1/4, 1/3, .5)
                close(d)
                expect(1/3, .5)
                close(c)
                expect(.5)
                print(label, "honored the setting, keyboard resize action and Balance Splits.", flush=True)

            for _ in range(6):
                b = split(b)
            expect(*(1/i for i in range(8, 1, -1)))
            print(label, "balanced a burst of splits into eight equal columns.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also run a private Rex desktop")
    args = parser.parse_args()
    for binary in (REX, SAURUS):
        if args.reference:
            check(binary, True)
        check(binary, False)
