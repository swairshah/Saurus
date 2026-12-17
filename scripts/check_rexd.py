#!/usr/bin/env python3
"""Opt-in test with a trusted local checkout. Builds the plugin in a disposable home."""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time
from unittest.mock import patch

from compare import endpoint, ROOT, SAURUS

PLUGIN = "tornikegomareli.rex-stack"
ACTIONS = {"rexstack_" + part for part in (
    "checkpoints", "claude", "files", "github", "monitor", "snapshot", "tui_setup"
)}


def until(probe, seconds=10):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        result = probe()
        if result:
            return result
        time.sleep(.15)
    raise AssertionError(f"Timed out waiting for {probe}")


def verify(stack, rexd, *, live_pi=False):
    # Never contact a logged-in agent or GitHub account in this test.
    with tempfile.TemporaryDirectory(prefix="saurus-tools.", dir="/tmp") as tmp:
        tools = Path(tmp)
        claude = tools / "claude"
        claude.write_text('#!/bin/sh\nprintf "%s\\n" "$REX_BLOCK" "$ENABLE_IDE_INTEGRATION" '
                          '"$CLAUDE_CODE_SSE_PORT" > "$HOME/ide-probe"\nread -r end\n')
        claude.chmod(0o700)
        gh = tools / "gh"
        gh.write_text('#!/bin/sh\necho "offline" >&2\nexit 1\n')
        gh.chmod(0o700)
        with patch.dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"],
                        REXSTACK_CLAUDE=str(claude), CLAUDE_CONFIG_DIR=str(tools / "claude-config"),
                        GH_CONFIG_DIR=str(tools / "gh-config")), endpoint(SAURUS) as lab:
            exercise(lab, stack, rexd, live_pi=live_pi)


def exercise(lab, stack, rexd, *, live_pi=False):
    home = lab.home
    env = dict(lab.env, SAURUS_HOME=str(home / "state"),
               npm_config_ignore_scripts="true", npm_config_audit="false",
               npm_config_fund="false", npm_config_cache=str(Path.home() / ".npm"))
    for name in ("GOPATH", "GOCACHE", "GOMODCACHE"):
        env[name] = subprocess.check_output(["go", "env", name], text=True).strip()
    if rexd:
        tools = home / "tools"
        tools.mkdir()
        (tools / "rexd").symlink_to(rexd)
        env["PATH"] = str(tools) + os.pathsep + env["PATH"]

    def call(*args):
        r = subprocess.run(args, env=env, cwd=home, text=True,
                           capture_output=True, timeout=180)
        assert r.returncode == 0, (args, r.stdout[-1000:], r.stderr[-1000:])
        return r.stdout

    def cli(*args):
        return call(SAURUS, "--autostart=false", *args)

    def manager(*args):
        return call(SAURUS, "rexd", *args)

    source = json.loads(cli("new", "base", "--json", "--shell=none", "--", "/bin/cat"))
    block, sid = source["block_id"], source["session_id"]
    manager("setup")
    assert 'require("rexd")' in (home / "init.lua").read_text()
    manager("install", stack)
    if os.getenv("SAURUS_TEST_REXD_LEGACY") == "1":
        shim = ROOT / "scripts/rexstack-legacy.sh"
        for flag in ("--install", "--install", "--remove", "--install"):
            call(shim, flag)

    def lua_actions():
        rows = json.loads(cli("keymap", "--json"))["actions"]
        return {a["name"] for a in rows if a["kind"] == "lua"}

    assert ACTIONS <= lua_actions()
    manager("set", PLUGIN, "snapshot_copy=false", f"snapshot_dir={home}")
    assert not (home / "rexd" / "state.json").exists()
    print("Loaded seven rex-stack actions in a separate rexd profile.", flush=True)
    # Seed one record from a previous server. A shell function records what
    # was typed without starting Claude Code or installing user hooks.
    rc = home / "bashrc"
    rc.write_text('PATH=/usr/bin:/bin\nclaude() { printf "%s\\n" "$@" > "$HOME/resumed"; }\n')
    restored = json.loads(cli("new", "restore", "--json", "--shell=none", "--",
                              "/bin/bash", "--noprofile", "--rcfile", rc, "-i"))
    record = home / "state/rexd/state/rex-stack/resume.json"
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps({"panes": {restored["block_id"]: {
        "session": "test-session", "cwd": str(home), "server": "previous-server"
    }}}))
    def background(op="status"):
        return json.loads(manager("background", op, "--json"))

    daemon = None
    if live_pi:
        assert background()["state"] == "off"
        assert background("on")["enabled"]
        until(lambda: background()["state"] == "running")
        assert background("on")["pid"] == background()["pid"]
    else:
        daemon = subprocess.Popen([SAURUS, "rexd", "daemon"], env=env, cwd=home)
    try:
        def ready():
            if daemon:
                assert daemon.poll() is None
            status = manager("status")
            return all(re.search(script + r"\s+running, pid \d+\s+0", status)
                       for script in ("checkpoints", "resume"))
        until(ready)
        until(lambda: "listening:" in manager("logs", PLUGIN))
        until(lambda: (home / "resumed").is_file())
        assert (home / "resumed").read_text().splitlines() == ["--resume", "test-session"]
        print("Resume sent the recorded ID to a test shell.", flush=True)
        repo = home / "project"
        repo.mkdir()

        def git(*args):
            return call("git", "-C", repo, *args).strip()

        git("init", "-q")
        (repo / "lab").write_text("original")
        git("add", "lab")
        git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "base")
        before = git("rev-parse", "HEAD")
        (repo / "lab").write_text("checkpoint content")
        script = (r'printf "%s\n" "$REX_BLOCK" "$REX_SESSION" "$REX_BIN_DIR" > context; '
                  r"printf '\033]7501;state=working:app=codex:msg=VGVzdA\007"
                  r"\033]7501;state=done\007'; read -r x")
        created = json.loads(cli("new", "project", "-c", repo, "--json",
                                 "--shell=none", "--", "/bin/sh", "-c", script))
        until(lambda: (repo / "context").exists())
        pane, session, bindir = (repo / "context").read_text().splitlines()
        assert pane == created["block_id"] and session == created["session_id"]
        assert (Path(bindir) / "rex").samefile(SAURUS)
        ref = until(lambda: git("for-each-ref", "--format=%(refname)", "refs/rexstack/checkpoints/"))
        assert git("show", f"{ref}:lab") == "checkpoint content"
        assert git("log", "-1", "--format=%s", ref) == "Test"
        assert git("rev-parse", "HEAD") == before and not git("diff", "--cached")
        print("Daemon received a later session's agent turn and saved a Git checkpoint.", flush=True)

        if os.getenv("SAURUS_TEST_REXD_DESKTOP") == "1":
            for leader in ("", "cmd+p"):
                if leader:
                    manager("set", PLUGIN, "leader=" + leader)
                mac = subprocess.run(
                    ["swift", "test", "--skip-build", "--filter", "desktopRexStack"],
                    cwd=ROOT, env=dict(env, SAURUS_REXD_LAB="1", SAURUS_TEST_HELPER=SAURUS,
                                       SAURUS_REXD_TEST_HOME=str(home), SAURUS_REXD_TEST_BLOCK=pane,
                                       SAURUS_REXD_LEADER=leader),
                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=100)
                assert mac.returncode == 0 and "desktopRexStack() passed" in mac.stdout, mac.stdout[-1800:]
                (home / "ide-probe").unlink()
                for image in home.glob("*.png"):
                    image.unlink()
                print(f"Mac {leader or 'ctrl+alt+shift'} passed all six shortcuts, the Files palette "
                      "toggle, checkpoint navigation, the IDE probe and PNG export.", flush=True)
                if leader:
                    print("Reassigned Files, removed its binding, toggled Monitor, and restored Files.", flush=True)

        cli("send", "-b", block, "sample output")
        cli("do", "-b", block, "rexstack_snapshot")
        png = until(lambda: next(home.glob("*.png"), None))
        assert png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")

        def panes():
            return {p["block_id"] for p in json.loads(
                cli("block", "ls", "-s", sid, "--json"))["blocks"]}

        # The PNG is complete before rex-stack dismisses its floating
        # confirmation. Don't count that pane as part of the next split.
        until(lambda: panes() == {block})
        print("Snapshot saved a PNG and dismissed its confirmation pane.", flush=True)

        def open_split(action):
            # rex-stack returns session.new_split, which lists every leaf in
            # the new layout. Each of these actions creates exactly one pane.
            existing = panes()
            result = json.loads(cli("do", "-b", block, action))
            split, = result["block_ids"]
            after = panes()
            assert split not in existing and after == existing | {split}, (action, result, existing, after)
            return split

        for action in ("rexstack_files", "rexstack_monitor", "rexstack_github"):
            split = open_split(action)
            time.sleep(.6)
            assert split in panes()
            row = json.loads(cli("block", "inspect", split, "--json"))
            assert not row.get("block", row).get("exited")
            cli("do", "-b", split, action)
            until(lambda: split not in panes())
            print(f"{action} opened and closed its own pane.", flush=True)
        ide = open_split("rexstack_claude")
        until(lambda: (home / "ide-probe").exists())
        name, active, port = (home / "ide-probe").read_text().splitlines()
        assert name == ide and active == "true" and int(port) > 0
        cli("block", "close", ide)
        print("The review bridge passed pane and IDE context to a stand-in for Claude.", flush=True)

        helper = home / "state/rexd/data/rexd/plugins" / PLUGIN / "bin/rexstack"
        spec = home / "button.json"
        spec.write_text(json.dumps({"root": "ok", "state": {}, "elements": {"ok": {
            "type": "Button", "children": [], "props": {"label": "Saurus test"},
            "on": {"press": {"action": "exit", "params": {"result": "confirmed"}}}
        }}}))
        command = '"$1" tui open "$2" > "$HOME/outcome" 2> "$HOME/tui.log"; read -r end'
        agent = json.loads(cli("new", "tui-test", "--json", "--shell=none", "--",
                               "/bin/sh", "-c", command, "lab", helper, spec))

        def tui_pane():
            rows = json.loads(cli("block", "ls", "-s", agent["session_id"], "--json"))
            return next((p["block_id"] for p in rows["blocks"] if p["label"] == "tui"), None)

        try:
            tui = until(tui_pane)
            until(lambda: "Saurus test" in cli("capture", "-b", tui, "--active", "--trim"))
            cli("send-key", "-b", tui, "enter")
            until(lambda: (home / "outcome").stat().st_size > 0)
            assert json.loads((home / "outcome").read_text())["result"] == "confirmed"
        except Exception:
            print((home / "tui.log").read_text()[-650:])
            raise
        print("A real Node TUI opened alongside its caller and returned the selection.", flush=True)
        assert ready()
        if live_pi:
            from check_live_pi import interactive_pi, NAME

            # Only terminate the child returned by this private server, after
            # checking the pidfile in the fixture's isolated rexd profile.
            pid = background()["pid"]
            assert int((home / "state/rexd/state/rexd/daemon.pid").read_text()) == pid
            os.kill(pid, signal.SIGTERM)
            until(lambda: background().get("pid", pid) != pid, 20)
            until(ready)
            until(lambda: "listening:" in manager("logs", PLUGIN))
            old = git("rev-parse", ref)
            with interactive_pi(lab, repo) as (model, _, pi, wait):
                lab("send", "-b", pi, "--submit", "Use only the local fixture.")
                assert model.requested.wait(8)
                assert wait("working")["msg"] == NAME
                (repo / "lab").write_text("changed during Pi turn")
                model.release.set()
                wait("done")
                until(lambda: git("rev-parse", ref) != old)
                assert git("show", f"{ref}:lab") == "changed during Pi turn"
                assert git("log", "-1", "--format=%s", ref) == NAME
                assert git("rev-parse", "HEAD") == before and not git("diff", "--cached")
                print("Restarted managed rexd. A live Pi turn triggered a Lua checkpoint without changing HEAD or the index.")
    except Exception:
        print(manager("logs", PLUGIN)[-1500:])
        raise
    finally:
        if daemon:
            daemon.terminate()
            daemon.wait(timeout=10)
        else:
            assert background("off")["state"] == "off"
    manager("remove", PLUGIN)
    assert ACTIONS.isdisjoint(lua_actions())
    print("Both scripts were running after configuration changes. Removal cleared all plugin actions.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stack", type=Path)
    parser.add_argument("--rexd", type=Path, help="Use this executable instead of rexd on PATH")
    parser.add_argument("--live-pi", action="store_true", help="Test managed rexd with installed Pi and a loopback model")
    args = parser.parse_args()
    verify(args.stack.resolve(), args.rexd.resolve() if args.rexd else None, live_pi=args.live_pi)
