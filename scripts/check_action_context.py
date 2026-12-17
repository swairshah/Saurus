"""Compare contextual actions on disposable, independently addressed Mac clients."""

import json
import sys
import time
from contextlib import contextmanager, ExitStack

from check_input import COLLECT
from check_remote_latency import delayed
from check_rex_desktop import desktop, wait_for
from check_session_traffic import metered_profile
from compare import endpoint, REX, SAURUS
from reverse import bridge


@contextmanager
def actions(lab, reference):
    with desktop(lab, reference, fresh=reference, test_actions=reference) as client, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, _):
        rows = wait_for("Mac catalog", lambda: json.loads(lab("-C", client, "actions", "--json")).get("actions"))
        titles = {row["name"]: row["title"] for row in rows}
        # The app registers its catalog before it has mounted the selected tab.
        time.sleep(.5)

        def perform(name, /, available=True, **args):
            request = send.start("client.perform", client_id=client, action=name, args=args, timeout_ms=3000)
            if available:
                reply = send.finish(request)
                assert reply["performed_by"] == client, (name, reply)
            else:
                error = send.finish(request, error="not_supported")
                assert error["status"] == 400, (name, error)
                assert error["message"] == f'''"{titles[name]}" isn't available here right now.''', (name, error)

        yield perform


def check(reference):
    with endpoint(REX if reference else SAURUS) as lab:
        session = json.loads(lab("new", "desk", "--json", "--shell=none", "--", "/bin/cat"))["session_id"]

        def order():
            state = json.loads(lab("session", "inspect", session, "--json"))
            return [w["window_id"] for w in state["windows"]]

        with actions(lab, reference) as perform:
            for name in [
                "client.notice.dismiss", "client.host.connect", "client.host.disconnect", "client.host.switch",
                "client.host.remove", "session.new.on_host", "client.host.forward_port",
                "client.host.close_port_forward", "client.navigate.back", "client.navigate.forward",
                "session.next", "session.previous", "session.collapse_others",
                "client.tab.next", "client.tab.previous", "client.tab.move.backward",
                "client.tab.move.forward", "client.tab.move_to_next_session",
                "client.tab.move_to_previous_session", "client.tab.close_others",
                "client.list.next", "client.list.previous", "client.mode.exit",
                "client.mode.exit_all", "client.key.forward", "client.key_hints.show",
                "client.find.next", "client.find.previous",
            ]:
                perform(name, False)
            # The comparison apps launch hidden, so an open list must not
            # claim to own the keyboard selection.
            for picker in ["client.palette.toggle", "session.switch"]:
                perform(picker)
                time.sleep(.3)
                perform("client.list.next", False)
                perform("client.list.previous", False)
                perform("client.palette.toggle")
            perform("client.tab.move", False, direction="forward")
            for index in [1, -1, 2, 9]:
                perform("client.tab.goto", index in (1, -1), index=index)

            for name in ["B", "C", "D"]:
                lab("window", "new", name, "-s", session, "--shell=none", "--", "/bin/cat")
            a, b, c, d = order()
            for layout in ["left", "above"]:
                perform("client.setting.interface.toolbar.layout", value=layout)
                time.sleep(.3)
                for tab, direction, expected in [
                    (a, "backward", [b, c, d, a]), (a, "forward", [a, b, c, d]),
                    (b, "backward", [b, a, c, d]), (b, "forward", [a, b, c, d]),
                ]:
                    perform("session.select", session_id=session, window_id=tab)
                    if direction == "forward":
                        perform("client.tab.move", direction=direction)
                    else:
                        perform("client.tab.move.backward")
                    wait_for(f"{layout} {direction}", lambda: order() == expected)
        print(("Rex" if reference else "Saurus") + ": contextual replies, four-tab order and wraparound passed.")


def check_pane_focus(reference, server, *, remote=False):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        local = lab
        if remote:
            address = stack.enter_context(delayed(lab, .120))
            local = metered_profile(stack, lab, False, address)
        left, right = lab.home / "left", lab.home / "right"

        def launch(path, *args):
            return json.loads(lab(*args, "--shell=none", "--json", "--",
                                  sys.executable, "-c", COLLECT, str(path), "plain"))

        session = launch(left, "new", "desk")
        first = session["initial_windows"][0]["block_ids"][0]
        launch(right, "split", "-b", first, "--split", "right")
        lab("focus", first)
        wait_for("terminal collectors", lambda: left.exists() and right.exists())
        with actions(local, reference) as perform:
            if remote:
                perform("session.select", session_id=session["session_id"])
            # Each call waits only for client.reply. Sleeping or inspecting
            # the layout between commands would hide a stale focus reply.
            for _ in range(3):
                for action, args, key in [
                    ("pane.focus.right", {}, "r"),
                    ("pane.focus_next", {}, "l"),
                    ("pane.focus_previous", {}, "p"),
                    ("pane.focus", {"direction": "left", "wrap": False}, "a"),
                ]:
                    perform(action, **args)
                    perform("pane.send_key", key=key)
            wait_for("twelve keys", lambda: left.stat().st_size + right.stat().st_size >= 12)
            actual = (left.read_bytes(), right.read_bytes())
            assert actual == (b"lalala", b"rprprp"), actual
        app = "Rex" if reference else "Saurus"
        target = "Rex" if server == REX else "Saurus"
        delay = " at 120 ms RTT" if remote else ""
        print(f"{app} on {target}{delay} delivered each key to the newly focused pane.")


def check_modes(reference, server):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text(
            'rex.mode("explicit", {exclusive = true})\n'
            'rex.bind("tools/j", "client.sidebar.toggle")\n'
        )
        lab("config", "reload")
        lab("new", "modes", "--shell=none", "--", "/bin/cat")
        with actions(lab, reference) as perform:
            for mode in ["", "unknown", "Explicit", "tools", "tools"]:
                perform("client.mode.enter", name=mode)
            perform("client.mode.exit")
            perform("client.mode.exit_all", False)
            for mode in ["explicit", "copy", "explicit"]:
                perform("client.mode.enter", name=mode)
            for _ in range(3):
                perform("client.mode.exit")
            perform("client.mode.exit", False)
            perform("client.mode.enter", name="explicit")
            perform("client.mode.exit_all")
            perform("client.mode.exit_all", False)
            for action, args in [
                ("exit", {}), ("move", {"to": "left"}), ("count", {"digit": 2}),
                ("select", {"mode": "char"}), ("swap_ends", {}),
                ("find_again", {"direction": "same"}), ("search_again", {"direction": "same"}),
            ]:
                perform("pane.copy_mode." + action, False, **args)
            perform("pane.copy_mode.enter")
            perform("pane.copy_mode.enter", False)
            perform("client.mode.exit_all", False)
            perform("pane.copy_mode.swap_ends", False)
            perform("pane.copy_mode.search_again", False, direction="same")
            perform("pane.copy_mode.find_again", direction="same")
            perform("pane.copy_mode.select", mode="char")
            perform("pane.copy_mode.move", to="left")
            perform("pane.copy_mode.swap_ends")
            perform("pane.copy_mode.exit")
            perform("pane.copy_mode.exit", False)
        app = "Rex" if reference else "Saurus"
        print(f"{app} with {'Rex' if server == REX else 'Saurus'} Server: key modes and copy actions passed.")


def check_saved_host():
    with endpoint(SAURUS) as lab, endpoint(REX) as peer:
        lab("new", "desk", "--shell=none", "--", "/bin/cat")
        peer("new", "remote", "--shell=none", "--", "/bin/cat")
        entry = {"host": {"label": "Studio", "endpoints": [peer.address]}}
        host = json.loads(lab("api", "call", "hosts.put", json.dumps(entry)))["host"]

        def online():
            clients = json.loads(peer("client", "ls", "--json"))["clients"]
            return any(c["connection_state"] == "connected" and c.get("session_ids") for c in clients)

        with actions(lab, False) as perform:
            wait_for("Rex attached", online)
            perform("client.host.connect", False, host=host["id"])
            for target in ["Unknown", "local", " "]:
                perform("client.host.disconnect", False, host=target)
            assert online()
            perform("client.host.disconnect", host="Studio")
            wait_for("Rex detached", lambda: not online())
            perform("client.host.disconnect", False, host="Studio")
            perform("client.host.connect", False, host="Unknown")
            perform("client.host.connect", host=host["id"])
            wait_for("Rex reattached", online)
        print("Only the requested saved host detached and reattached.")


if __name__ == "__main__":
    check(True)
    check(False)
    for server in (REX, SAURUS):
        check_pane_focus(True, server)
        check_pane_focus(False, server)
        check_pane_focus(False, server, remote=True)
    check_modes(True, REX)
    check_modes(False, SAURUS)
    check_modes(False, REX)
    check_saved_host()
