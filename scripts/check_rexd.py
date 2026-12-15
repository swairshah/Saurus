#!/usr/bin/env python3
"""Opt-in test with a trusted local checkout. Builds the plugin in a disposable home."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time

from compare import endpoint, SAURUS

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


def verify(stack, rexd):
    with endpoint(SAURUS) as lab:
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
        assert ACTIONS <= json.loads(cli("keymap", "--json"))["actions"].keys()
        manager("set", PLUGIN, "snapshot_copy=false", f"snapshot_dir={home}")
        assert not (home / "rexd" / "state.json").exists()
        print("Loaded seven rex-stack actions in a separate rexd profile.", flush=True)

        daemon = subprocess.Popen([SAURUS, "rexd", "daemon"], env=env, cwd=home)
        try:
            def ready():
                assert daemon.poll() is None
                status = manager("status")
                return all(re.search(script + r"\s+running, pid \d+\s+0", status)
                           for script in ("checkpoints", "resume"))
            until(ready)
            until(lambda: "listening:" in manager("logs", PLUGIN))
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
            assert pane == created["block_id"] and session == created["session_id"], (pane,session,bindir,created)
            assert (Path(bindir) / "rex").samefile(SAURUS)
            ref = until(lambda: git("for-each-ref", "--format=%(refname)", "refs/rexstack/checkpoints/"))
            assert git("show", f"{ref}:lab") == "checkpoint content"
            assert git("log", "-1", "--format=%s", ref) == "Test"
            assert git("rev-parse", "HEAD") == before and not git("diff", "--cached")
            print("Daemon received a later session's agent turn and saved a Git checkpoint.", flush=True)

            cli("send", "-b", block, "sample output")
            cli("do", "-b", block, "rexstack_snapshot")
            png = until(lambda: next(home.glob("*.png"), None))
            assert png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")
            print("Snapshot saved a PNG without copying it.", flush=True)

            def panes():
                return {p["block_id"] for p in json.loads(
                    cli("block", "ls", "-s", sid, "--json"))["blocks"]}

            for action in ("rexstack_files", "rexstack_monitor"):
                result = json.loads(cli("do", "-b", block, action))
                split = result["block_id"]
                time.sleep(.6)
                assert split in panes()
                cli("do", "-b", split, action)
                until(lambda: split not in panes())
                print(f"{action} opened and closed its own pane.", flush=True)
            assert ready()
        except Exception:
            print(manager("logs", PLUGIN)[-1500:])
            raise
        finally:
            daemon.terminate()
            daemon.wait(timeout=10)
        manager("remove", PLUGIN)
        assert ACTIONS.isdisjoint(json.loads(cli("keymap", "--json"))["actions"])
        print("Both scripts stayed up without restarts. Removal cleared all plugin actions.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stack", type=Path)
    parser.add_argument("--rexd", type=Path, help="Use this executable instead of rexd on PATH")
    args = parser.parse_args()
    verify(args.stack.resolve(), args.rexd.resolve() if args.rexd else None)
