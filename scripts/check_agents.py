#!/usr/bin/env python3
"""Agent configuration checks in empty, disposable accounts only."""
from compare import REX, SAURUS
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def compare(executable):
    with TemporaryDirectory(prefix="saurus-skills.", dir="/tmp") as sandbox:
        home = Path(sandbox)
        env = {"HOME":sandbox, "PATH":"/usr/bin:/bin"}
        def skill(*args):
            return json.loads(subprocess.check_output([executable,"skill",*args,"--json"],cwd=home,env=env,timeout=10))
        def status():
            return {a["id"]: [i["state"] for i in a["items"]] for a in skill("status")["harnesses"] if a["id"] in common}
        # The installed Rex build predates the documented agy integration.
        common = ("claude", "codex", "opencode", "pi")
        agents = [part for name in common for part in ("--agent",name)]
        missing = status()
        preview = skill("setup",*agents,"--dry-run")
        assert not (home/".agents").exists() and status() == missing
        assert all(Path(row["path"]).is_relative_to(home) for row in preview["steps"] if row.get("path"))
        skill("setup",*agents,"--session-naming")
        installed = status()
        hooks = [home/".claude/settings.json", home/".codex/hooks.json"]
        before = [p.read_bytes() for p in hooks]
        for raw in before:
            entries = json.loads(raw)["hooks"]
            for event in ["SessionStart","UserPromptSubmit"]:
                assert len(entries[event]) == 1
                if executable == SAURUS:
                    command = entries[event][0]["hooks"][0]["command"]
                    local = {**env, "PATH":str(Path(executable).absolute().parent)+":"+env["PATH"]}
                    assert not subprocess.check_output(["/bin/sh","-c",command],cwd=home,env=local,timeout=4)
                    result = subprocess.check_output(["/bin/sh","-c",command],cwd=home,
                        env={**local,"SAURUS_BLOCK":"block:test"},input=b'{"prompt":"PRIVATE TEST PROMPT"}',timeout=4)
                    assert b"PRIVATE TEST PROMPT" not in result
                    assert json.loads(result)["hookSpecificOutput"]["hookEventName"] == event
        skill("setup",*agents)
        assert before == [p.read_bytes() for p in hooks]
        skill("remove",*agents)
        assert status() == missing
        return missing,installed,sorted((s["kind"],s["change"]) for s in preview["steps"])


assert compare(SAURUS)==compare(REX)
print("The two agent setup commands matched on initial status, preview steps, installation and removal.")
