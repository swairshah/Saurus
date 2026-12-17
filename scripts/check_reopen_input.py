"""Check the destination of input sent immediately after Undo Close."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import time

from check_cold_input import RECORDER, check_log, job
from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import endpoint, REX, ROOT, SAURUS
from reverse import bridge


def tab(lab, sid, name, *, screen="primary"):
    path = lab.home / name
    window = json.loads(lab("window", "new", name, "-s", sid, "--json", "--shell=none",
                            "--", sys.executable, "-I", "-u", "-c", RECORDER, str(path), screen))
    wait_for("terminal collector", path.exists)
    return window["window_id"], window["block_ids"][0], path


def pid(lab, bid):
    return json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]


def native(server, *, helper=SAURUS):
    with endpoint(server) as lab, endpoint(SAURUS) as other, delayed(lab, .120) as address:
        sid, first, a = job(lab, "Work")
        _, right, f = job(lab, "Right", split=first)
        _, second, b = tab(lab, sid, "Second")
        _, third, c = tab(lab, sid, "Third")
        _, solo, d = job(lab, "Solo")
        _, away, e = job(other, "Away")

        def identities():
            view = json.loads(lab("session", "inspect", sid, "--json"))
            return ([w["window_id"] for w in view["windows"]],
                    [pid(lab, block) for block in (first, right, second, third, solo)], pid(other, away))

        before = identities()
        env = dict(lab.env, SAURUS_REOPEN_ADDRESS=address, SAURUS_OTHER_ADDRESS=other.address,
                   SAURUS_TEST_HELPER=os.path.abspath(helper), SAURUS_SPLIT_TARGET=right)
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "remoteReopenTyping"],
                             cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, timeout=60)
        if run.returncode or "remoteReopenTyping() passed" not in run.stdout:
            raise AssertionError((run.stdout[-1900:], [p.read_text() for p in (a, b, c, d, e, f)]))
        assert before == identities()
        for path, expected in [(a, ""), (b, "aababd"), (c, "c"), (d, "ef"), (e, ""), (f, "gh")]:
            check_log(path, expected)
        for line in run.stdout.splitlines():
            if line.startswith("Undo to Ghostty viewport"):
                print(Path(server).name, Path(helper).name, line)
        print(Path(server).name, "restored six processes and their tab order. "
              "Immediate keys, cancellation, two pending undos, a host switch, a pane and a split tab passed.")


def packaged(reference, primary=True, *, server=REX, trials=1):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        revision = json.loads(lab("api", "call", "server.version", "{}"))["api_revision"]
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter))
        local = metered_profile(stack, lab, primary, address)
        # Avoid unread-output confirmation sheets in a hidden desktop.
        # The native test above keeps echo on and checks the viewport too.
        sid, _, first = job(lab, "Work", screen="quiet")
        wid, target, last = tab(lab, sid, "Later", screen="quiet")
        original = pid(lab, target)
        client = stack.enter_context(desktop(local, reference, relay_pids=meter, fresh=reference,
                                             test_actions=reference))
        control = lab.address if primary else local.address
        send, _ = stack.enter_context(bridge([SAURUS, "-S", control, "--autostart=false"],
                                             local.env, raw=True))
        wait_for("desktop actions", lambda: json.loads(local("-C", client, "actions", "--json"))["actions"])

        def act(action, **args):
            return send("client.perform", client_id=client, action=action, args=args, timeout_ms=5000)

        def count():
            return len(json.loads(lab("session", "inspect", sid, "--json"))["windows"])

        act("session.select", session_id=sid, window_id=wid)
        time.sleep(.8)
        act("pane.send_key", key="s")
        wait_for("initial target", lambda: last.read_bytes())
        samples = []
        for i in range(trials):
            if i:
                # Let the previous restore finish its display handshake.
                time.sleep(.8)
            act("client.tab.close")
            wait_for("tab closed", lambda: count() == 1)
            time.sleep(.65)
            act("pane.send_key", key="a")
            wait_for("neighbor", lambda: len(first.read_bytes().splitlines()) > i)
            start = time.monotonic()
            act("session.undo_close")
            act("pane.send_key", key="b")
            wait_for("tab restored", lambda: count() == 2)
            wait_for("first key", lambda: len(last.read_bytes().splitlines()) > 1 + 2 * i or
                     len(first.read_bytes().splitlines()) > i + 1)
            check_log(first, "a" * (i + 1))
            arrived = check_log(last, "s" + "bc" * i + "b")[-1]
            samples.append(round(1000 * (arrived - start)))
            act("pane.send_key", key="c")
            wait_for("next key", lambda: len(last.read_bytes().splitlines()) >= 3 + 2 * i)
            check_log(last, "s" + "bc" * (i + 1))
            check_log(first, "a" * (i + 1))
            assert pid(lab, target) == original
        print("Rex" if reference else "Saurus", "primary" if primary else "saved host", f"API {revision}",
              median(samples), "ms median from undo to first key at the restored PTY.", samples, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="include a hidden, private Rex Mac profile")
    parser.add_argument("--rex-server", default=REX, help="launch this Rex server binary while keeping the current CLI")
    parser.add_argument("--trials", type=int, default=1, help="repeated closes per packaged app and connection")
    parser.add_argument("--baseline", help="also measure native viewport echoes with an older helper")
    args = parser.parse_args()
    if args.trials < 1:
        parser.error("--trials must be positive")
    if args.reference:
        packaged(True, server=args.rex_server, trials=args.trials)
    packaged(False, server=args.rex_server, trials=args.trials)
    packaged(False, False, server=args.rex_server, trials=args.trials)
    for binary in (args.rex_server, SAURUS):
        if args.baseline:
            native(binary, helper=args.baseline)
        native(binary)
