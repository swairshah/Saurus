#!/usr/bin/env python3
"""Check agy skill setup, isolated hook execution and optional Mac settings."""

import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
from tempfile import TemporaryDirectory

from compare import ROOT, SAURUS

EXISTING = {"example": {"SessionStart": [{"type": "command", "command": "true"}]}}
BLOCK = "block:fbf5937a-3f4e-4f2e-a49b-8068ecd38293"


def check(home, desktop):
    cli = Path(SAURUS).absolute()
    env = dict(HOME=str(home), PATH=f"{cli.parent}:/usr/bin:/bin")
    project = home / "project"
    project.mkdir()
    env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
    subprocess.run(["git", "init", "-q"], cwd=project, env=env, check=True)

    def skill(*args):
        return json.loads(subprocess.check_output([cli, "skill", *args, "--json"],
                                                  env=env, cwd=project, timeout=6))

    fallback, = skill("setup", "--dry-run")["steps"]
    assert fallback["kind"] == "skill" and "agy" in fallback["harnesses"]
    tool = home / ".local/bin/agy"
    tool.parent.mkdir(parents=True)
    tool.symlink_to(shutil.which("agy") or "/usr/bin/true")
    agy, = skill("status", "--agent", "agy")["harnesses"]
    assert agy["detected"] and not (home / ".gemini").exists()
    account = home / ".gemini/config/hooks.json"
    for hook, scope, base in [(account, [], home), (project / ".agents/hooks.json", ["--project"], project)]:
        guide = base / ".agents/skills/saurus/SKILL.md"
        hook.parent.mkdir(parents=True, exist_ok=True)
        hook.write_text(json.dumps(EXISTING))
        before = hook.read_bytes()
        plan = skill("setup", "--dry-run", *scope)
        assert {step["path"] for step in plan["steps"]} == {str(hook), str(guide.parent)}
        assert hook.read_bytes() == before and not guide.exists()
        flags = [*scope, "--agent", "agy"]
        skill("setup", *flags, "--session-naming")
        assert guide.exists()
        config = json.loads(hook.read_text())
        assert config["example"] == EXISTING["example"] and set(config["saurus"]) == {"SessionStart"}
        handler, = config["saurus"]["SessionStart"]
        assert handler["type"] == "command"
        saved = hook.read_bytes()
        assert all(s["change"] == "unchanged" for s in skill("setup", *flags)["steps"])
        assert saved == hook.read_bytes()

        def run(**context):
            return subprocess.check_output(["/bin/sh", "-c", handler["command"]], env=dict(env, **context),
                                           input=b'{"lastUserInput":"secret text","conversationId":"private-id"}',
                                           cwd=project, timeout=3)

        assert not run()
        result = run(SAURUS_BLOCK=BLOCK)
        message = json.loads(result)["injectSteps"][0]["systemMessage"]["systemMessage"]
        assert "SAURUS_BLOCK" in message and "session rename" in message
        assert all(item not in message for item in [BLOCK, "secret text", "private-id"])
        assert run(SAURUS_BLOCK="block:changed") == result
        skill("remove", *flags)
        assert json.loads(hook.read_text()) == EXISTING and not guide.exists()
    print("Antigravity account and project hooks preserved other entries and injected portable context.")
    if desktop:
        helper = home / "setup"
        command = shlex.join(["/usr/bin/env", "-i", *(f"{k}={v}" for k, v in env.items()), str(cli)])
        helper.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
        helper.chmod(0o700)
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopAntigravitySetup"],
                                env=dict(os.environ, SAURUS_AGY_SETUP=str(helper), SAURUS_AGY_HOME=str(home)),
                                cwd=ROOT, text=True, capture_output=True, timeout=45)
        output = result.stdout + result.stderr
        assert result.returncode == 0 and "desktopAntigravitySetup() passed" in output, output[-1400:]
        print("Mac Integrations preview, install, refresh, session naming and removal passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--desktop", action="store_true", help="exercise the Mac settings controller")
    args = parser.parse_args()
    with TemporaryDirectory(dir="/tmp") as tmp:
        check(Path(tmp).resolve(), args.desktop)
