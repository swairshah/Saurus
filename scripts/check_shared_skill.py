#!/usr/bin/env python3
"""Check Pi and OpenCode loading the shared guide and calling Lua inside a Saurus pane."""

from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shlex
import shutil
import subprocess
from tempfile import TemporaryDirectory
import threading

from check_agent_context import ACTION
from check_agent_resume import KEY, Model, prepare
from check_resume import SAURUS, server, wait_for


class SharedModel(Model):
    def chat_content(self, data):
        tools = {tool["function"]["name"] for tool in data.get("tools", [])}
        text = json.dumps(data["messages"])
        if "tool_worker" in text:
            self.server.reply = text
        if "Targeting the right terminal" in text and "saurus do -b BLOCK ACTION" in text:
            self.server.loaded = True
        if "skill" in tools and "<id>saurus</id>" in text and "tool_load" not in text and not self.server.loaded:
            return self.call("load", "skill", dict(id="saurus"))
        if self.server.loaded and "tool_worker" not in text:
            for name in ("shell", "bash"):
                if name in tools:
                    return self.call("worker", name, dict(command="saurus do fixture_split"))
        return super().chat_content(data)

    def call(self, identifier, name, args):
        assert identifier not in self.server.calls
        self.server.calls.add(identifier)
        command = dict(index=0, id="tool_" + identifier, type="function",
                       function=dict(name=name, arguments=json.dumps(args)))
        return dict(role="assistant", tool_calls=[command]), "tool_calls"


def check(home, model, agent):
    model.loaded, model.reply, model.calls = False, "", set()
    model.continued = threading.Event()
    cwd = home / "project"
    cwd.mkdir()
    env = prepare(home, cwd, "pi", SAURUS, model)
    env.update(PI_CODING_AGENT_DIR=str(home / ".pi/agent"), OPENCODE_DISABLE_AUTOUPDATE="1",
               OPENCODE_DISABLE_DEFAULT_PLUGINS="1", OPENCODE_DISABLE_MODELS_FETCH="1",
               OPENCODE_DISABLE_LSP_DOWNLOAD="1", OPENCODE_DISABLE_SHARE="1")
    (home / "init.lua").write_text(ACTION)
    subprocess.run([SAURUS, "skill", "setup", "--agent", agent], env=env, cwd=cwd, check=True,
                   stdout=subprocess.PIPE, timeout=8)
    args = ["pi", "--no-session", "-p", "/skill:saurus"]
    if agent == "opencode":
        tool = shutil.which("opencode")
        assert tool, "Install OpenCode 2.x to run this optional check"
        provider = dict(name="Local", package="@opencode/ai/providers/openai-compatible",
                        settings=dict(baseURL=f"http://127.0.0.1:{model.server_port}/v1", apiKey=KEY),
                        models=dict(coder=dict(modelID="fixture", limit=dict(context=32768, output=8192),
                                               capabilities=dict(tools=True, input=["text"], output=["text"]))))
        config = home / ".config/opencode/opencode.json"
        config.parent.mkdir(parents=True)
        config.write_text(json.dumps(dict(model="local/coder", providers=dict(local=provider))))
        args = [tool, "run", "--standalone", "-m", "local/coder", "@saurus Open the fixture worker."]
        if shutil.which("sandbox-exec"):
            # Restrict the standalone client to local transports on macOS.
            policy = """(version 1)(allow default)(deny network*)
             (allow network-bind network-inbound (local ip "localhost:*"))
             (allow network-outbound (remote ip "localhost:*"))
             (allow network* (local unix-socket)(remote unix-socket))
             (deny mach-lookup (global-name "com.apple.securityd"))"""
            args = ["/usr/bin/sandbox-exec", "-p", policy, *args]

    with server(SAURUS, home, profile=env, client=SAURUS) as lab:
        info = json.loads(lab("new", "fixture", "--json", "--cwd", str(cwd)))
        tab = info["initial_windows"][0]
        caller = tab["block_ids"][0]
        session = info["session_id"]
        other = json.loads(lab("new", "other", "--json", "--shell=none", "--", "/bin/cat"))
        lab("send", "-b", caller, "--submit", shlex.join(args))
        try:
            wait_for(agent + " tool response", lambda: model.reply, 18)
        except AssertionError:
            print("loaded", model.loaded, "calls", model.calls)
            print(lab("capture", "-b", caller, "--trim")[-512:])
            raise
        rows = json.loads(lab("block", "ls", "-s", session, "--json"))["blocks"]
        worker, = [row for row in rows if row.get("label") == "worker"]
        assert worker["window_id"] == tab["window_id"] and model.loaded
        assert model.calls == ({"load", "worker"} if agent == "opencode" else {"worker"})
        assert len(json.loads(lab("block", "ls", "-s", other["session_id"], "--json"))["blocks"]) == 1
        assert all(value in model.reply for value in (caller, session, worker["block_id"]))
    print(f"{agent} loaded the shared Saurus guide and invoked a Lua split beside its own pane.")


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), SharedModel) as model:
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            for agent in ["pi", "opencode"]:
                with TemporaryDirectory(dir="/tmp") as tmp:
                    check(Path(tmp).resolve(), model, agent)
        finally:
            model.shutdown()
            thread.join()
