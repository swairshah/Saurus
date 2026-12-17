#!/usr/bin/env python3
"""Run an installed Claude Code hook and an agent-triggered Lua split without an account."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import re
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
    def claude_content(self, data):
        messages = json.dumps(data["messages"])
        if "toolu_split" in messages:
            self.server.result = messages
        elif any(tool.get("name") == "Bash" for tool in data.get("tools", [])):
            text = json.dumps([data.get("system"), data["messages"]])
            block = re.search(r"SAURUS_BLOCK=(block:[0-9a-f-]{36})", text)
            self.server.received = [i for i in self.server.ids if i in text]
            if block and block[1] == self.server.ids[0] and self.server.received == self.server.ids:
                # The only permitted tool request is fixed except for the verified test block.
                command = f"saurus do -b {block[1]} fixture_split"
                self.event("content_block_start", index=0,
                           content_block=dict(type="tool_use", id="toolu_split", name="Bash", input={}))
                self.event("content_block_delta", index=0, delta=dict(
                    type="input_json_delta", partial_json=json.dumps(dict(command=command))))
                return "tool_use"
        return super().claude_content(data)


def check(home, model):
    cwd = home / "work space"
    cwd.mkdir()
    env = prepare(home, cwd, "claude", SAURUS, model)
    (home / "init.lua").write_text(ACTION)
    model.received, model.result = [], ""
    with server(SAURUS, home, profile=env, client=SAURUS) as lab:
        info = json.loads(lab("new", "caller", "--cwd", str(cwd), "--json"))
        tab = info["initial_windows"][0]
        session = info["session_id"]
        block = tab["block_ids"][0]
        model.ids = [block, tab["window_id"], session]
        other = json.loads(lab("new", "other", "--json", "--shell=none", "--", "/bin/cat"))
        command = f"saurus do -b {block} fixture_split"
        settings = home / ".claude/settings.json"
        config = json.loads(settings.read_text())
        config["permissions"] = {"allow": [f"Bash({command})"]}
        settings.write_text(json.dumps(config))

        def state():
            return json.loads(lab("block", "call", "program_status", "-b", block))["records"]

        def blocks(sid):
            return json.loads(lab("block", "ls", "-s", sid, "--json"))["blocks"]

        lab("send", "-b", block, "--submit", "claude --tools Bash")
        wait_for("agent ready", lambda: any(r["state"] == "idle" for r in state()), 15)
        lab("send", "-b", block, "--submit", "Open the fixture worker in my tab.")
        wait_for("agent tool result", lambda: model.result or ANSWER in lab("capture", "-b", block, "--trim"), 20)
        assert model.received == model.ids, model.received
        worker, = [r for r in blocks(session) if r.get("label") == "worker"]
        assert worker["window_id"] == tab["window_id"] and len(blocks(other["session_id"])) == 1
        assert all(v in model.result for v in (worker["block_id"], session, block))
        print("Claude received the hook IDs and invoked Lua in the correct tab with two sessions open.")


if __name__ == "__main__":
    with TemporaryDirectory(dir="/tmp") as tmp, ThreadingHTTPServer(("127.0.0.1", 0), SplitModel) as model:
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            check(Path(tmp).resolve(), model)
        finally:
            model.shutdown()
            thread.join()
