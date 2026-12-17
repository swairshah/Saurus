#!/usr/bin/env python3
"""Exercise packaged Mac clients using the Rex CLI and disposable Unix sockets.

Run after scripts/build.sh. Pass --reference to also launch isolated hidden
instances of /Applications/Rex.app against each server. No default client is
targeted and the test never changes the user's registered hosts or settings.
"""
import argparse
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import time
import uuid

from compare import endpoint, REX, ROOT, SAURUS
from check_mac_actions import catalog, compare, shared_actions


def output(*args, **kwargs):
    return subprocess.check_output(args, timeout=20, text=True, **kwargs)


def wait_for(description, probe, seconds=8):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = probe()
        if result:
            return result
        time.sleep(.06)
    raise TimeoutError(description)


def desktop_copy(home, env, reference, reuse=False):
    # A separate bundle ID prevents window restoration or shared defaults.
    name = "Rex Lab" if reference else "Saurus Lab"
    app = home / (name + ".app")
    if reuse:
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        assert info["CFBundleIdentifier"].startswith("local.saurus.lab.") and info["LSEnvironment"] == env
        return app
    origin = Path("/Applications/Rex.app") if reference else ROOT / "dist/Saurus.app"
    output("ditto", origin, app)
    info = app / "Contents/Info.plist"
    props = plistlib.loads(info.read_bytes())
    props.update(CFBundleIdentifier="local.saurus.lab." + uuid.uuid4().hex,
                 CFBundleName=name, CFBundleDisplayName=name, LSEnvironment=env)
    info.write_bytes(plistlib.dumps(props))
    output("codesign", "-fs", "-", app)
    output("codesign", "--verify", "--deep", "--strict", app)
    return app


def lab_window(home, name):
    number, bounds = lab_window_frame(home, name)
    return number, bounds[2:]


def lab_window_frame(home, name):
    """Identify only the workspace in a fresh, hidden desktop copy."""
    import AppKit
    import Quartz

    # Never fall back to a desktop-wide capture or match a window by title.
    app = home / f"{name} Lab.app"
    ident = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
    if not ident.startswith("local.saurus.lab."):
        raise RuntimeError("Expected a disposable bundle")
    instance, = AppKit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(ident)
    if not instance.isHidden() or Path(instance.bundleURL().path()).resolve() != app.resolve():
        raise RuntimeError("Expected a hidden copy in the lab profile")
    pid = instance.processIdentifier()

    def ready_window():
        windows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, 0)
        matches = [w for w in windows if w["kCGWindowOwnerPID"] == pid and
                   w["kCGWindowBounds"]["Width"] >= 650 and
                   w["kCGWindowBounds"]["Height"] >= 390]
        if len(matches) == 1:
            return matches[0]

    window = wait_for(f"{name} lab workspace window", ready_window)
    if instance.isTerminated() or not instance.isHidden():
        raise RuntimeError("Lab app changed while waiting for the window")
    number = int(window["kCGWindowNumber"])
    if number <= 0:
        raise RuntimeError("Missing lab window")
    bounds = window["kCGWindowBounds"]
    return number, tuple(int(bounds[k]) for k in ("X", "Y", "Width", "Height"))


@contextmanager
def desktop(lab, reference, *, relay_pids=None, fresh=False, launch_url=None, last_window=None,
            reuse=False, test_actions=False, local_choice=None, client_server=None, window_size=None):
    root = lab.home
    env = {k: lab.env[k] for k in ("HOME", "SHELL", "ZDOTDIR", "XDG_CONFIG_HOME", "XDG_STATE_HOME",
                                   "XDG_DATA_HOME", "REX_CONFIG", "SAURUS_CONFIG", "SAURUS_HOME",
                                   "SAURUS_SOCKET")}
    env.update(REX_HOME=lab.address, CFFIXED_USER_HOME=str(root), XDG_RUNTIME_DIR=str(root),
               TMPDIR=str(root))
    if local_choice is not None:
        assert not reference and not last_window and root.name.startswith("saurus-compare.")
        # Resolve the two standard sockets inside the disposable home.
        env.update(SAURUS_SOCKET="", SAURUS_HOME="")
    if reference:
        app = desktop_copy(root, env, True, reuse) if fresh else Path("/Applications/Rex.app")
        for path in ("rex", "Library/Application Support/rex", ".local/state/rex", ".local/state/rex/run"):
            directory = root / path
            directory.mkdir(parents=True, exist_ok=True)
            link = directory / "server.sock"
            if reuse:
                assert link.is_symlink() and link.resolve() == (root / "server.sock").resolve()
            else:
                link.symlink_to(root / "server.sock")
        # Check discovery in this environment before launching a second Rex.
        sessions = json.loads(output(REX, "--autostart=false", "ls", "--json", cwd=root,
                                     env=dict(lab.env, **env)))["sessions"]
        private = json.loads(lab("ls", "--json"))["sessions"]
        if [s["session_id"] for s in sessions] != [s["session_id"] for s in private]:
            raise RuntimeError("Rex default address does not point to the lab")
    else:
        app = desktop_copy(root, env, False, reuse)

    executable = app / "Contents/MacOS" / ("Rex" if reference else "Saurus")

    def processes():
        return {int(line.split(None, 1)[0]) for line in output("ps", "-axo", "pid=,comm=").splitlines()
                if line.strip().endswith(str(executable))}

    prior = processes()
    marker = "-SaurusComparisonRun"

    def ours():
        for pid in processes() - prior:
            args = subprocess.run(["ps", "-p", str(pid), "-o", "args="], capture_output=True,
                                  text=True, timeout=5).stdout
            if f"{marker} {root} " in args:
                yield pid

    def client():
        # A saved server choice can move a relaunched app to a different
        # socket without changing its bundle, home or launch environment.
        rows = json.loads((client_server or lab)("client", "ls", "--json")).get("clients") or []
        for row in rows:
            if (row.get("info") or {}).get("kind") != "app" or row.get("connection_state") != "connected":
                continue
            pid = row["principal"]["pid"]
            if relay_pids is not None and pid == os.getpid():
                # On a metered primary socket only the relay can identify
                # the caller. Saurus uses its copy of the CLI as a child.
                callers = set(ours())
                if not reference:
                    helper = app / "Contents/Helpers/saurus"
                    listing = output("ps", "-axo", "pid=,ppid=,comm=").splitlines()
                    children = (line.split(None, 2) for line in listing if line.strip().endswith(str(helper)))
                    callers = {int(child) for child, parent, _ in children if int(parent) in callers}
                if any(caller in relay_pids for caller in callers):
                    return row["client_id"]
                continue
            # Saurus connects via its bundled CLI child. Rex connects directly.
            if not reference:
                pid = int(output("ps", "-p", str(pid), "-o", "ppid="))
            if pid in ours():
                return row["client_id"]

    args = ["/usr/bin/open", "-ngj"]
    for key, value in env.items():
        args.extend(["--env", f"{key}={value}"])
    # Only opt in for the lifetime of an isolated, test-owned bundle.
    # Fresh profile tests still exercise the default refusal.
    options = []
    if test_actions:
        assert fresh and reference and app.parent == lab.home and not reuse
        options = ["-Onboarding.firstRun", "not-needed", "-rex.client.remoteControl", "YES"]
    if not reference and not fresh:
        options = ["-didOpenWorkspace", "YES",
                   "-preferences", '{ "general.client.remote_control" = "true"; }']
    if window_size is not None:
        # Rex's fresh window size varies even on the same display. Use
        # AppKit's frame argument for this process only. No defaults write.
        assert not reference and not reuse and app.parent == lab.home
        import AppKit
        screen = AppKit.NSScreen.mainScreen().visibleFrame()
        width, height = window_size
        x = round(screen.origin.x + (screen.size.width - width) / 2)
        y = round(screen.origin.y + (screen.size.height - height) / 2)
        frame = (x, y, width, height, *screen.origin, *screen.size)
        options.extend(["-NSWindow Frame workspace-AppWindow-1",
                        " ".join(str(int(v)) for v in frame) + " "])
    if local_choice:
        options.extend(["-localServerChoice", local_choice])
    if not reference and last_window:
        # Supply the saved selection as a launch argument for the disposable
        # profile. Leave the installed application's preferences untouched.
        saved = "(" + ",".join(json.dumps(part) for part in last_window) + ")"
        options.extend(["-lastWorkspace." + env["SAURUS_SOCKET"], saved])
    try:
        target = ["-a", app, launch_url] if launch_url else [app]
        output(*args, *target, "--args", marker, root, "-ApplePersistenceIgnoreState", "YES",
               "-SUEnableAutomaticChecks", "NO", "-SUAutomaticallyUpdate", "NO", *options)
        yield wait_for("no identified lab desktop on the private socket", client, 15)
    finally:
        for pid in ours():
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        wait_for("lab app did not exit", lambda: not list(ours()))


def check_default_control(server, reference):
    """A new profile advertises actions but refuses to run external ones."""
    with endpoint(server) as lab:
        row = json.loads(lab("new", "Primary", "--json", "--shell=none", "--", "/bin/cat"))
        block = row["initial_windows"][0]["block_ids"][0]
        with desktop(lab, reference, fresh=True) as client:
            def registered():
                entries = json.loads(lab("-C", client, "actions", "--json"))["actions"]
                return any(a["name"] == "pane.send_key" for a in entries)

            wait_for("action catalog on a fresh profile", registered)
            info = json.loads(lab("client", "inspect", client, "--json"))["client"]["info"]
            assert info["kind"] == "app" and info["platform"] == "macos" and info.get("label")

            def describe(cli, *args):
                text = output(cli, "-S", lab.address, "--autostart=false", "client", *args,
                              env=lab.env, cwd=lab.home)
                return re.sub(r"\b\d+s ago\b", "0s ago", text)

            for args in [("ls", "-s", "Primary"), ("inspect", client)]:
                assert describe(SAURUS, *args) == describe(REX, *args), args
            for cli in (REX, SAURUS):
                proc = subprocess.run([cli, "-S", lab.address, "--autostart=false", "-C", client,
                                       "do", "pane.send_key", "key=a"], env=lab.env, cwd=lab.home,
                                      capture_output=True, text=True, timeout=8)
                assert proc.returncode and "remote control" in proc.stderr.lower(), proc.stderr
            assert not lab("capture", "-b", block, "--trim").strip()
            assert not json.loads(lab("api", "call", "hosts.list", "{}"))["hosts"]
        print(f"Fresh {'Rex' if reference else 'Saurus'}.app on {Path(server).name} "
              "matched directory and action output and rejected both external key requests.")
        return info["label"]


def check_catalog(reference, actual):
    reference = shared_actions(reference)
    compare(catalog(reference), catalog(actual))
    # Compare the terms used for discovery. The prose explaining each action
    # and argument is written for Saurus and can differ from the reference.
    def metadata(row):
        properties = row.get("args", {}).get("properties", {})
        return (row["name"], row["title"].replace("Rex", "Saurus"), row["keywords"],
                bool(row.get("description")), {k for k, v in properties.items() if v.get("description")})

    for before, after in zip(reference, actual):
        assert metadata(before) == metadata(after), (metadata(before), metadata(after))
    print(f"Matched the names, order, terms, schemas and help coverage of {len(reference)} Mac actions.")


def check_last_tab(server, reference):
    """The next key must resume this window's previous split, even with an empty group."""
    with endpoint(server) as lab:
        def create(label):
            result = json.loads(lab("new", label, "--json", "--shell=none", "--", "/bin/cat"))
            window = result["initial_windows"][0]
            return result["session_id"], window["window_id"], window["block_ids"][0]

        _, _, other = create("First")
        closing, wid, last = create("Closing")
        previous, _, left = create("Previous")
        lab("split", "-b", left, "--shell=none", "--", "/bin/cat")
        split = json.loads(lab("session", "inspect", previous, "--json"))["windows"][0]
        right = split["focused_block_id"]
        assert left != right
        _, _, newest = create("Newest")
        with desktop(lab, reference) as client:
            def action(name, *args):
                lab("-C", client, "do", name, *args)

            def typed(key, pane):
                time.sleep(.3)
                action("pane.send_key", "key=" + key)
                wait_for("missing key " + key, lambda: lab("capture", "-b", pane, "--trim").strip().endswith(key))

            action("session.select", "session_id=" + previous)
            typed("a", right)
            action("session.select", "session_id=" + closing)
            typed("b", last)
            lab("api", "call", "session.close_window", json.dumps(
                dict(session_id=closing, window_id=wid, keep_session=True)))
            # Rex.app may destroy the empty group under its default close preference.
            live = {row["session_id"] for row in json.loads(lab("ls", "--json"))["sessions"]}
            if closing in live:
                assert not json.loads(lab("session", "inspect", closing, "--json")).get("windows")
            typed("c", right)
            for untouched in (left, other, newest):
                assert not lab("capture", "-b", untouched, "--trim").strip()
        print(f"{'Rex' if reference else 'Saurus'}.app resumed the previous split on {Path(server).name}.")


def check_visited_tabs(server, reference, remote=False):
    """Check real ownership on a primary server or a saved secondary host."""
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        local = lab
        if remote:
            local = stack.enter_context(endpoint(SAURUS))
            local("new", "Local", "--shell=none", "--", "/bin/cat")
            host = {"label": "Remote", "endpoints": [lab.address]}
            local("api", "call", "hosts.put", json.dumps({"host": host}))
        visits = []
        for index in range(4):
            name = f"Session{index}"
            lab("new", name, "--shell=none", "--", "/bin/cat")
            for tab in range(2):
                lab("window", "new", f"tab{tab}", "-s", name, "--shell=none", "--", "/bin/cat")
            tree = json.loads(lab("session", "inspect", name, "--json"))
            visits.extend((tree["session_id"], w["window_id"], w["focused_block_id"])
                          for w in tree["windows"])

        def owner(block):
            return json.loads(lab("block", "call", "size", "-b", block))["owner"]

        with desktop(local, reference) as client:
            def attached():
                if not reference and not remote:
                    # Native saurus.subscribe sends every session in one
                    # snapshot and does not register separate public attaches.
                    actions = json.loads(local("-C", client, "actions", "--json"))
                    return any(a["kind"] == "client" for a in actions.get("actions") or [])
                ids = {sid for sid, _, _ in visits}
                return any(ids.issubset(row.get("session_ids") or [])
                           for row in json.loads(lab("client", "ls", "--json"))["clients"])
            wait_for("all four sessions attached", attached)
            for sid, wid, block in visits:
                local("-C", client, "do", "session.select", "session_id=" + sid, "window_id=" + wid)
                wait_for("visit tab " + wid, lambda: owner(block))
            last = owner(visits[-1][-1])
            assert last and all(owner(block) == last for _, _, block in visits)
            if remote:
                local("-C", client, "do", "client.tab.goto", "index=1")
                wait_for("release after switching hosts",
                         lambda: not any(owner(block) for _, _, block in visits))
            print(f"{'Rex' if reference else 'Saurus'}.app retained 12 visited grids across four "
                  f"sessions on {'secondary' if remote else 'primary'} {Path(server).name}.")


def check(server, reference):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        lab("new", "Lab", "--shell=none", "--", "/bin/cat")
        lab("window", "new", "second", "-s", "Lab", "--shell=none", "--", "/bin/cat")
        sid = json.loads(lab("ls", "--json"))["sessions"][0]["session_id"]

        def view():
            return json.loads(lab("session", "inspect", sid, "--json"))

        def change(method, **args):
            lab("api", "call", "session." + method, json.dumps(dict(session_id=sid, **args)))

        first, second = [w["window_id"] for w in view()["windows"]]
        local = lab
        if not reference and server == REX:
            # Saurus uses a local helper for Mac actions, and its public
            # protocol adapter to connect a remote Rex host.
            local = stack.enter_context(endpoint(SAURUS))
            local("new", "Desktop", "--shell=none", "--", "/bin/cat")
            host = {"label": "Remote", "endpoints": [lab.address]}
            local("api", "call", "hosts.put", json.dumps({"host": host}))
        with desktop(local, reference) as client:
            def actions():
                result = json.loads(local("-C", client, "actions", "--json"))
                return [a for a in result.get("actions") or [] if a["kind"] == "client"]

            offered = wait_for("desktop action registration", actions)
            if local is not lab:
                def attached():
                    clients = json.loads(lab("client", "ls", "--json"))["clients"]
                    return any(sid in (c.get("session_ids") or []) for c in clients)
                wait_for("remote attachment", attached)

            def perform(action, **args):
                local("-C", client, "do", action, *[f"{key}={value}" for key, value in args.items()])

            def owns(block):
                return json.loads(lab("block", "call", "size", "-b", block))["owner"]

            expected = {w["focused_block_id"]: [] for w in view()["windows"]}

            def verify(key, selected, shared, pane=None):
                # Allow another client's events to reach the window before
                # sending the next key through the desktop action dispatcher.
                time.sleep(.3)
                perform("pane.send_key", key=key)
                perform("pane.send_key", key="enter")
                bid = pane or next(w["focused_block_id"] for w in view()["windows"] if w["window_id"] == selected)
                expected[bid].extend([key, key])  # terminal echo followed by cat

                def matches():
                    state = view()
                    if state["active_window_id"] != shared:
                        raise AssertionError(f"step {key} changed the shared active tab")
                    active = next(w for w in state["windows"] if w["window_id"] == selected)
                    if active["focused_block_id"] != bid:
                        raise AssertionError(f"step {key} changed the wrong pane")
                    actual = {block: lab("capture", "-b", block, "--trim").rstrip("\n").splitlines()
                              for block in expected}
                    return actual == expected

                wait_for(f"step {key} input did not reach only the selected terminal", matches, 4)

            perform("session.select", session_id=sid)
            verify("a", second, second)
            perform("client.tab.goto", index=1 if local is lab else 2)
            verify("b", first, second)
            change("set_label", label="Renamed")
            verify("c", first, second)
            perform("session.select", session_id=sid, window_id=second)
            verify("d", second, second)
            if server == REX:
                # Both Mac apps should keep the two visited terminals live.
                def both_owned():
                    a, b = [owns(bid) for bid in expected]
                    return a if a and a == b else None

                owner = wait_for("two live tabs after returning to the second", both_owned)
            change("focus_window", window_id=first)
            verify("e", second, first)
            lab("window", "new", "third", "-s", sid, "--shell=none", "--", "/bin/cat")
            created = view()["windows"][-1]
            third = created["window_id"]
            expected[created["focused_block_id"]] = []
            verify("f", second, third)
            perform("client.tab.goto", index=1 if local is lab else 2)
            verify("g", first, third)
            change("focus_window", window_id=second)
            verify("h", first, second)
            del expected[view()["windows"][0]["focused_block_id"]]
            change("close_window", window_id=first)
            verify("i", second, second)

            # Actual pane focus is shared. Navigate a split while a second
            # client points the server's default at a different tab.
            left = view()["windows"][0]["focused_block_id"]
            lab("split", "-b", left, "--shell=none", "--", "/bin/cat")
            right = view()["windows"][0]["focused_block_id"]
            expected[right] = []
            change("focus_window", window_id=third)
            verify("j", second, third, right)
            perform("pane.focus", direction="left")
            verify("k", second, third, right)
            change("focus_window", window_id=second)
            change("focus_block", block_id=right)
            time.sleep(.3)
            perform("pane.focus", direction="left")
            verify("l", second, second, left)
            # With two splits, verify exactly which pane moves. A no-op
            # implementation also passes the single-pane background case.
            other_left = created["focused_block_id"]
            lab("split", "-b", other_left, "--shell=none", "--", "/bin/cat")
            other_right = view()["windows"][1]["focused_block_id"]
            expected[other_right] = []
            for key, action, target in [("m", "pane.focus.left", other_left),
                                        ("n", "pane.focus_next", other_right),
                                        ("o", "pane.focus_previous", other_left)]:
                time.sleep(.3)
                perform(action)
                wait_for(f"{action} on the shared active tab", lambda:
                         view()["windows"][1]["focused_block_id"] == target)
                verify(key, second, third, left)
            if local is not lab:
                # A third tab should keep both visited splits ready. Returning
                # to the local machine must release every remote grid.
                perform("session.select", session_id=sid, window_id=third)
                wait_for("third tab", lambda: owns(other_left) == owner and owns(other_right) == owner)
                lab("window", "new", "fourth", "-s", sid, "--shell=none", "--", "/bin/cat")
                fourth = view()["windows"][-1]
                time.sleep(.3)
                perform("session.select", session_id=sid, window_id=fourth["window_id"])
                last = fourth["focused_block_id"]
                visited = (last, other_left, other_right, left, right)
                wait_for("earlier splits still live", lambda: all(owns(b) == owner for b in visited))
                perform("client.tab.goto", index=1)
                wait_for("remote host released", lambda: not any(owns(b) for b in visited))
                print("Saurus.app retained the visited splits and released all grids on host switch.")
        print(f"{'Rex' if reference else 'Saurus'}.app on {Path(server).name} passed all 15 input and focus checks.")
        return offered


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also test the installed Rex.app")
    options = parser.parse_args()
    label = check_default_control(SAURUS, False)
    if options.reference:
        for server, reference in [(REX, True), (REX, False), (SAURUS, True)]:
            assert check_default_control(server, reference) == label
        check_visited_tabs(REX, True)
        check_last_tab(REX, True)
        check_last_tab(SAURUS, True)
        baseline = check(REX, True)
        on_saurus = check(SAURUS, True)
        assert baseline == on_saurus
    check_visited_tabs(SAURUS, False)
    check_visited_tabs(REX, False, remote=True)
    check_last_tab(SAURUS, False)
    check_last_tab(REX, False)
    current = check(SAURUS, False)
    on_rex = check(REX, False)
    assert current == on_rex
    if options.reference:
        check_catalog(baseline, current)
