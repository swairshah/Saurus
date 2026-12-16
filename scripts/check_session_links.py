#!/usr/bin/env python3
"""Exercise Launch Services on disposable copies, with only private session IDs."""
import argparse
from contextlib import ExitStack
import json
from pathlib import Path
import plistlib
import subprocess
import time

from check_rex_desktop import desktop, wait_for
from compare import endpoint, REX, SAURUS


def check(server, *, reference=False, remote=False, cold=False):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        local = lab
        if remote:
            local = stack.enter_context(endpoint(SAURUS))
            local("new", "Local", "--shell=none", "--", "/bin/cat")
            host = {"label": "Studio", "endpoints": [lab.address]}
            local("api", "call", "hosts.put", json.dumps({"host": host}))

        def new(name):
            obj = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/cat"))
            row = obj["initial_windows"][0]
            return obj["session_id"], row["window_id"], row["block_ids"][0]

        def owner(block):
            return json.loads(lab("block", "call", "size", "-b", block)).get("owner")

        def selected():
            state = json.loads(lab("session", "inspect", split, "--json"))
            return state["windows"][0]["focused_block_id"]

        _, unrelated, _ = new("First")
        session, _, plain = new("Plain")
        tab_session, tab, tab_block = new("Tabs")
        second = json.loads(lab("window", "new", "Other", "-s", tab_session, "--json",
                                "--shell=none", "--", "/bin/cat"))
        split, window, left = new("Split")
        lab("split", "-b", left, "--shell=none", "--", "/bin/cat")
        assert selected() != left
        old, _, remaining = new("Surviving")
        # The reference may start on the first session and Saurus on the
        # last. Neither default should own any of the target terminals.
        new("Last")
        prefix = "rex://session/" if reference else "saurus://session/"
        launch = prefix + session if cold else None
        app = local.home / ("Rex Lab.app" if reference else "Saurus Lab.app")
        def local_sessions():
            return {row["session_id"] for row in json.loads(local("ls", "--json"))["sessions"]}

        before = local_sessions()
        with desktop(local, reference, fresh=True, launch_url=launch):
            if not reference:
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
                assert [s for t in info["CFBundleURLTypes"] for s in t["CFBundleURLSchemes"]] == ["saurus"]

            def send(url):
                # Specify this disposable app, never the user's URL handler.
                subprocess.run(["/usr/bin/open", "-g", "-a", app, url], check=True, timeout=5)

            if not cold:
                if remote:
                    wait_for("saved remote client", lambda: any(
                        (row.get("info") or {}).get("kind") == "app"
                        for row in json.loads(lab("client", "ls", "--json"))["clients"]))
                assert not owner(plain)
                send(prefix + "Plain")
                time.sleep(.25)
                assert not owner(plain), "resolved a display name as a session ID"
                send(prefix + session)
            wait_for("plain link", lambda: owner(plain))
            if cold and not reference:
                assert local_sessions() == before, "session link created an extra local session"
            # Both clients can keep a previously visited tab's grid. Start
            # on the other tab and observe the first one becoming owned.
            send(prefix + tab_session)
            wait_for("session's active tab", lambda: owner(second["block_ids"][0]))
            assert not owner(tab_block)
            send(prefix + tab_session + "?window_id=" + tab)
            wait_for("specific tab", lambda: owner(tab_block))
            send("rex://session/" + split + "?window_id=" + window + "&block_id=" + left)
            wait_for("first split pane", lambda: selected() == left)
            assert not owner(remaining)
            send(prefix + old.replace(":", "%3A") + "?window_id=" + unrelated)
            wait_for("stale tab fallback", lambda: owner(remaining))
            clients = json.loads(local("client", "ls", "--json"))["clients"]
            assert sum((row.get("info") or {}).get("kind") == "app"
                       for row in clients) == 1, "opened another workspace"
            print(f"{app.stem} on {'saved' if remote else 'primary'} {Path(server).name} "
                  f"({'cold' if cold else 'running'}) opened session, tab, split and stale links.", flush=True)


def check_folders():
    # File URLs share the cold-launch entry point with session links.
    with endpoint(SAURUS) as lab:
        lab("new", "Desk", "--shell=none", "--", "/bin/cat")
        folders = [(lab.home / name).resolve() for name in ("Cold launch", "Running app")]
        for folder in folders:
            folder.mkdir()

        def windows():
            return json.loads(lab("session", "inspect", "Desk", "--json"))["windows"]

        with desktop(lab, False, fresh=True, launch_url=folders[0]):
            for count, folder in enumerate(folders, 2):
                if count > 2:
                    subprocess.run(["/usr/bin/open", "-g", "-a", lab.home / "Saurus Lab.app", folder],
                                   check=True, timeout=5)
                wait_for("Finder tab", lambda: len(windows()) >= count)
                assert len(json.loads(lab("ls", "--json"))["sessions"]) == 1
                assert len(windows()) == count
                pane = windows()[-1]["focused_block_id"]
                process = json.loads(lab("block", "call", "process", "-b", pane))
                assert Path(process["child"]["cwd"]).resolve() == folder
            print("Finder opened one tab per folder on cold launch and in the running app.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", action="store_true", help="also check the installed Rex client")
    args = parser.parse_args()
    if args.reference:
        check(REX, reference=True)
    check(SAURUS)
    check(REX, remote=True)
    check(SAURUS, remote=True, cold=True)
    check_folders()
