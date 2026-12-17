#!/usr/bin/env python3
"""Run Claude Code and Codex hooks and an agent-triggered Lua split without an account."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
import threading

from check_agent_resume import ANSWER, Model, prepare
from check_resume import SAURUS, server, wait_for


ACTION = """
rex.action{
  name = "fixture_split", title = "Start test worker",
  run = function(ctx)
    local result = assert(rex.session.new_split{
      anchor_id = ctx.block_id, direction = "horizontal", side = "after", focus = false,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell", label = "worker",
        options = {shell = "none", command = {"/bin/cat"}},
      },
    })
    return {worker = result.block_ids[1], caller = ctx.block_id, session = ctx.session_id}
  end,
}
"""


class SplitModel(Model):
    def target(self, text):
        block = re.search(r"SAURUS_BLOCK=(block:[0-9a-f-]{36})", text)
        self.server.received = [i for i in self.server.ids if i in text]
        if block and block[1] == self.server.ids[0] and self.server.received == self.server.ids:
            return f"saurus do -b {block[1]} fixture_split"

    def response_item(self, data):
        items = data["input"]
        for item in items:
            if item.get("type") == "function_call_output" and item.get("call_id") == "call_split":
                self.server.result = item["output"]
                break
        else:
            if any(tool.get("name") == "exec_command" for tool in data.get("tools", [])):
                command = self.target(json.dumps(items))
                if command:
                    return dict(id="fc_split", type="function_call", call_id="call_split",
                                name="exec_command", status="completed",
                                arguments=json.dumps(dict(cmd=command, login=False)))
        return super().response_item(data)

    def claude_content(self, data):
        messages = json.dumps(data["messages"])
        if "toolu_split" in messages:
            self.server.result = messages
        elif any(tool.get("name") == "Bash" for tool in data.get("tools", [])):
            text = json.dumps([data.get("system"), data["messages"]])
            command = self.target(text)
            if command:
                self.event("content_block_start", index=0,
                           content_block=dict(type="tool_use", id="toolu_split", name="Bash", input={}))
                self.event("content_block_delta", index=0, delta=dict(
                    type="input_json_delta", partial_json=json.dumps(dict(command=command))))
                return "tool_use"
        return super().claude_content(data)


def configure_codex(home, cwd, env):
    # Only the private fixture socket is allowlisted. Keep file access read-only.
    assert env["CODEX_HOME"] == str(home / ".codex") and env["HOME"] == str(home)
    config = home / ".codex/config.toml"
    config.write_text(config.read_text().replace('sandbox_mode = "read-only"', 'default_permissions = "fixture"') + f"""
[features]
network_proxy = true
[permissions.fixture.filesystem]
":root" = "read"
[permissions.fixture.network]
enabled = true
[permissions.fixture.network.unix_sockets]
"{home}/server.sock" = "allow"
""")
    subprocess.run([SAURUS, "skill", "setup", "--agent", "codex", "--json"], env=env, cwd=cwd,
                   check=True, stdout=subprocess.DEVNULL, timeout=8)
    hooks = json.loads((home / ".codex/hooks.json").read_text())["hooks"]
    assert set(hooks) == {"SessionStart", "UserPromptSubmit"}
    for event, entries in hooks.items():
        command = ('if [ -n "$SAURUS_BLOCK" ]; then saurus skill context '
                   + event + ' --session-naming=false 2>/dev/null || true; fi')
        assert entries == [{"hooks": [{"type": "command", "command": command}]}]


def check(home, model, agent):
    cwd = home / "work space"
    cwd.mkdir()
    env = prepare(home, cwd, agent, SAURUS, model)
    if agent == "codex":
        configure_codex(home, cwd, env)
    (home / "init.lua").write_text(ACTION)
    model.received, model.result = [], ""
    with server(SAURUS, home, profile=env, client=SAURUS) as lab:
        info = json.loads(lab("new", "caller", "--cwd", str(cwd), "--json"))
        tab = info["initial_windows"][0]
        session = info["session_id"]
        block = tab["block_ids"][0]
        model.ids = [block, tab["window_id"], session]
        other = json.loads(lab("new", "other", "--json", "--shell=none", "--", "/bin/cat"))
        if agent == "claude":
            command = f"saurus do -b {block} fixture_split"
            settings = home / ".claude/settings.json"
            config = json.loads(settings.read_text())
            config["permissions"] = {"allow": [f"Bash({command})"]}
            settings.write_text(json.dumps(config))

        def state():
            return json.loads(lab("block", "call", "program_status", "-b", block))["records"]

        def blocks(sid):
            return json.loads(lab("block", "ls", "-s", sid, "--json"))["blocks"]

        def capture():
            return lab("capture", "-b", block, "--trim")

        lab("send", "-b", block, "--submit", "claude --tools Bash" if agent == "claude" else "codex")
        if agent == "codex":
            # Approve the two verified hooks in the disposable profile only.
            wait_for("review", lambda: "Hooks need review" in capture(), 15)
            screen = capture()
            assert "2 hooks are new" in screen and "› 1. Review hooks" in screen
            lab("send-key", "-b", block, "down")
            wait_for("fixture hooks selected", lambda: "› 2. Trust all and continue" in capture())
            lab("send-key", "-b", block, "enter")
            wait_for("review closed", lambda: "Ask Codex to do anything" in capture() and "review" not in capture())
        wait_for("agent ready", lambda: any(r["state"] == "idle" for r in state()), 15)
        lab("send", "-b", block, "--submit", "Open the fixture worker in my tab.")
        wait_for("agent tool result", lambda: model.result or ANSWER in capture(), 20)
        assert model.received == model.ids, model.received
        worker, = [r for r in blocks(session) if r.get("label") == "worker"]
        assert worker["window_id"] == tab["window_id"] and len(blocks(other["session_id"])) == 1
        assert all(v in model.result for v in (worker["block_id"], session, block))
        if agent == "codex":
            wait_for("finished response", lambda: ANSWER in capture())
            lab("send", "-b", block, "--submit", "/exit")
            wait_for("shell", lambda: json.loads(lab("block", "call", "process", "-b", block))["foreground"]["name"] == "zsh")
        print(f"{agent} received the hook IDs and invoked Lua in the correct tab with two sessions open.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--agent", choices=["claude", "codex"])
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), SplitModel) as model:
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            for agent in ([args.agent] if args.agent else ["claude", "codex"]):
                with TemporaryDirectory(dir="/tmp") as tmp:
                    check(Path(tmp).resolve(), model, agent)
        finally:
            model.shutdown()
            thread.join()
