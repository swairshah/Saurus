"""Measure Close Other Tabs on hidden Mac clients sharing the same simulated latency."""
import argparse
from contextlib import ExitStack
import json
import time

from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import Meter, metered_profile
from compare import REX, SAURUS, endpoint
from reverse import bridge


def measure(reference, rounds=3):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(REX))
        meter = Meter()
        address = stack.enter_context(delayed(lab, .120, meter=meter))
        local = metered_profile(stack, lab, primary=True, address=address)
        for name in ("Work", "Group"):
            lab("new", name, "--shell=none", "--", "/bin/cat")
        for index in range(1, 8):
            lab("window", "new", f"tab-{index}", "-s", "Group", "--shell=none", "--", "/bin/cat")
        view = json.loads(lab("session", "inspect", "Group", "--json"))
        sid = view["session_id"]
        ids = [w["window_id"] for w in view["windows"]]

        def processes():
            return [json.loads(lab("block", "call", "process", "-b", w["focused_block_id"]))["child"]["pid"]
                    for w in view["windows"]]

        original = processes()
        client = stack.enter_context(desktop(local, reference, relay_pids=meter,
                                             fresh=reference, test_actions=reference))
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        send, _ = stack.enter_context(bridge(cmd, local.env, raw=True))
        # Keep the observer outside the relay. The timed interval includes
        # client.perform delivery, and ends when the server layout changes.
        poll, _ = stack.enter_context(bridge(cmd, local.env, raw=True))
        poll("session.attach", session_id=sid)

        def order():
            return [ids.index(w["window_id"]) for w in poll("session.view", session_id=sid)["windows"]]

        wait_for("app actions", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
        elapsed = []
        for _ in range(rounds):
            send("client.perform", client_id=client, action="session.select",
                 args={"session_id": sid, "window_id": ids[1]})
            time.sleep(.55)  # Let initial layout and display ownership settle before starting.
            assert order() == list(range(8))
            start = time.monotonic()
            token = send.start("client.perform", client_id=client, action="client.tab.close_others")
            while order() != [1]:
                if time.monotonic() - start > 5:
                    raise TimeoutError(f"Close Other Tabs left {order()}")
                time.sleep(.008)
            elapsed.append(round(1000 * (time.monotonic() - start)))
            send.finish(token)
            # Confirm that the fast path kept a separate undo record per tab.
            expected = [1]
            for index in (7, 6, 5, 4, 3, 2, 0):
                send("client.perform", client_id=client, action="session.undo_close", args={})
                expected = sorted([index, *expected])
                wait_for(f"undo tab {index}", lambda: order() == expected)
            assert processes() == original
        print("Rex" if reference else "Saurus", "seven sibling closes in ms", elapsed,
              "with all PIDs and undo order preserved", flush=True)
        return elapsed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also launch an isolated copy of Rex")
    args = parser.parse_args()
    if args.reference:
        measure(True)
    measure(False)
