"""Run all three sample Lua modules using disposable Saurus and Rex profiles."""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
import time

from check_remote_latency import delayed
from compare import ROOT, REX, SAURUS, endpoint
from reverse import bridge


def check(server):
    with endpoint(server) as lab:
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]

        def call(*args):
            return json.loads(subprocess.check_output(
                [*cli, *args], cwd=lab.home, env=lab.env, timeout=10))

        shutil.copytree(ROOT / "examples/plugins", lab.home / "plugins")
        shutil.copyfile(ROOT / "examples/plugins.lua", lab.home / "init.lua")
        assert not call("config", "check", "--json").get("diagnostics")
        assert not call("config", "reload", "--json").get("diagnostics")
        keys = call("keymap", "--json")
        for name in ("git_title", "scratch_shell", "agent_inbox"):
            assert name in json.dumps(keys), name

        repo = lab.home / "Demo checkout"
        repo.mkdir()

        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
                 "-c", "commit.gpgsign=false", *args],
                env=lab.env, cwd=repo, text=True, timeout=5).strip()

        git("init", "-q", "-b", "main")
        created = call("new", "demo", "--json", "-c", str(repo), "--shell=none", "--", "/bin/cat")
        bid, sid = created["block_id"], created["session_id"]

        def action(name):
            return call("do", "-b", bid, name)

        def tab():
            return call("session", "inspect", sid, "--json")["windows"][0]

        assert action("git_title") == tab()["label"] == "Demo checkout · main"
        git("commit", "-q", "--allow-empty", "-m", "base")
        git("checkout", "-q", "--detach")
        title = "Demo checkout · " + git("rev-parse", "--short", "HEAD")
        assert action("git_title") == tab()["label"] == title
        assert action("agent_inbox")["count"] == 0

        opened = action("scratch_shell")
        scratch = opened["block_id"]

        def shell():
            # On macOS the PTY child may be login, with zsh in the foreground.
            for _ in range(40):
                p = call("block", "call", "process", "-b", scratch)
                process = p.get("foreground") or p["child"]
                if process.get("cwd") and process["name"] != "login":
                    return process
                time.sleep(.05)
            raise TimeoutError("Scratch shell never reported its directory")

        process = shell()
        assert opened["visible"] and tab()["focused_block_id"] == scratch
        assert Path(process["cwd"]).samefile(repo)
        assert action("scratch_shell") == {"block_id": scratch, "visible": False}
        assert tab()["focused_block_id"] == bid
        call("config", "reload", "--json")
        assert action("scratch_shell") == opened and shell()["pid"] == process["pid"]
        assert not action("scratch_shell")["visible"]

        lab("split", "-b", bid, "--split", "right", "--shell=none", "--", "/bin/sh", "-c",
            r"printf '\033]7501;state=blocked:app=claude:msg=QXBwcm92ZQ\007'; read -r done")
        other = tab()["focused_block_id"]
        assert other not in (bid, scratch)
        lab("focus", bid)
        for _ in range(20):
            if call("block", "call", "program_status", "-b", other).get("records"):
                break
            time.sleep(.05)
        with bridge(cli, lab.env) as (send, until):
            send("saurus.subscribe", label="Test")
            until(lambda m: m["type"] == "state")
            for cancel in (True, False):
                token = send.start("client.action", action="agent_inbox", session_id=sid, block_id=bid)
                request = until(lambda m: m["type"] == "event" and
                                m["payload"]["type"] == "client_prompt_requested")["payload"]["payload"]
                items = request["prompt"]["items"]
                assert len(items) == 1 and items[0]["id"] == other and items[0]["subtitle"] == "Approve", items
                result = {"cancelled": True} if cancel else {"ids": [other]}
                send("client.reply", call_id=request["call_id"], result=result)
                answer = send.finish(token)["result"]
                assert answer["count"] == 1 and answer.get("selected") == (None if cancel else other)
                assert tab()["focused_block_id"] == (bid if cancel else other)
        print(f"{Path(server).name} passed Git titles, scratch shell reuse and agent picker cancel/focus.")


def mac_inbox(server, destination):
    with endpoint(server) as local, endpoint(destination) as remote, delayed(remote, .120) as address:
        shutil.copytree(ROOT / "examples/plugins", local.home / "plugins")
        shutil.copyfile(ROOT / "examples/plugins.lua", local.home / "init.lua")
        local("config", "reload")
        env = dict(local.env, SAURUS_INBOX_LOCAL=local.address, SAURUS_INBOX_REMOTE=address,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        for lab, name in ((local, "LOCAL"), (remote, "REMOTE")):
            lab("new", "main", "--shell=none", "--", "/bin/cat")
            # The agent is in another tab, behind a different focused split.
            tab = json.loads(lab("window", "new", "Review", "-s", "main", "--json",
                                 "--shell=none", "--", "/bin/sh", "-c",
                                 r"printf '\033]7501;state=blocked:app=claude:msg=QXBwcm92ZQ\007'; exec /bin/cat"))
            block = tab["block_ids"][0]
            lab("split", "-b", block, "--split", "right", "--shell=none", "--", "/bin/cat")
            lab("window", "new", "Moved", "-s", "main", "--shell=none", "--", "/bin/cat")
            env["SAURUS_AGENT_" + name] = block
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopAgentInbox"],
                             env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             timeout=45)
        assert run.returncode == 0 and "desktopAgentInbox() passed" in run.stdout, run.stdout[-1700:]
        print(f"{Path(server).name} → {Path(destination).name} jumped to a blocked agent in another tab.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac", action="store_true", help="include native agent picker tests after swift test")
    args = parser.parse_args()
    for server in (SAURUS, REX):
        check(server)
        if args.mac:
            for destination in (SAURUS, REX):
                mac_inbox(server, destination)
