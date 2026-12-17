"""Launch disposable, hidden copies of the Mac apps against a lab server.

Needs a logged-in GUI session. ``lab_window`` additionally imports PyObjC
(AppKit and Quartz), which is why those imports stay inside the functions.
"""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import uuid

from lab.server import REX, ROOT
from lab.wait import wait_for


def output(*args, **kwargs):
    return subprocess.check_output(args, timeout=20, text=True, **kwargs)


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

    window = wait_for(ready_window, desc=f"{name} lab workspace window")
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
                                  text=True, timeout=5, check=False).stdout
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
        yield wait_for(client, 15, desc="no identified lab desktop on the private socket")
    finally:
        for pid in ours():
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        wait_for(lambda: not list(ours()), desc="lab app did not exit")
