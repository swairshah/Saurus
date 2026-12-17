#!/usr/bin/env python3
"""Run real interactive agents against local fixtures across two server restarts."""

import argparse
import json
import select
import shutil
import subprocess
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory

from check_resume import REX, SAURUS, record, server, wait_for

FIRST, SECOND = "Saurus turn one 713", "Saurus followup 427"
ANSWER = "Fixture response 591"
KEY = "local-fixture-only"


class Model(BaseHTTPRequestHandler):
    """Only serve text. No credentials, upstream requests or tool calls."""

    def log_message(self, *_):
        pass

    def event(self, name, **payload):
        body = json.dumps(dict(type=name, **payload))
        self.wfile.write(f"event: {name}\ndata: {body}\n\n".encode())

    def claude_content(self, data):
        self.event("content_block_start", index=0, content_block=dict(type="text", text=""))
        self.event("content_block_delta", index=0, delta=dict(type="text_delta", text=ANSWER))
        return "end_turn"

    def chat_content(self, data):
        return {"role": "assistant", "content": ANSWER}, "stop"

    def response_item(self, data):
        return dict(id="msg_local", type="message", role="assistant", status="completed",
                    content=[dict(type="output_text", text=ANSWER)])

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        messages = data.get("messages", data.get("input", []))
        history = json.dumps(messages)
        if all(value in history for value in (FIRST, ANSWER, SECOND)):
            self.server.continued.set()
        self.send_response(200)
        streaming = data.get("stream") and "count_tokens" not in self.path
        self.send_header("Content-Type", "text/event-stream" if streaming else "application/json")
        self.end_headers()
        if "count_tokens" in self.path:
            self.wfile.write(b'{"input_tokens":12}')
        elif self.path.startswith("/v1/messages"):
            message = dict(id="msg_local", type="message", role="assistant", model=data["model"],
                           content=[], stop_reason=None, stop_sequence=None, usage=dict(input_tokens=12, output_tokens=1))
            if not streaming:
                message.update(content=[dict(type="text", text=ANSWER)], stop_reason="end_turn")
                self.wfile.write(json.dumps(message).encode())
                return
            self.event("message_start", message=message)
            reason = self.claude_content(data)
            self.event("content_block_stop", index=0)
            self.event("message_delta", delta=dict(stop_reason=reason, stop_sequence=None), usage=dict(output_tokens=5))
            self.event("message_stop")
        elif self.path == "/v1/chat/completions":
            content, finish = self.chat_content(data)
            for delta, reason in [(content, None), ({}, finish)]:
                data = dict(id="local", object="chat.completion.chunk", created=int(time.time()),
                            model="fixture", choices=[dict(index=0, delta=delta, finish_reason=reason)])
                self.wfile.write(b"data: " + json.dumps(data).encode() + b"\n\n")
            self.wfile.write(b"data: [DONE]\n\n")
        elif self.path == "/v1/responses":
            item = self.response_item(data)
            self.event("response.created", response=dict(id="resp_local", status="in_progress"))
            self.event("response.output_item.done", output_index=0, item=item)
            self.event("response.completed", response=dict(id="resp_local", status="completed", output=[item]))
        else:
            raise AssertionError(self.path)


def prepare(home, cwd, agent, exe, model):
    path = shutil.which(agent)
    assert path, f"Install {agent} before running this optional integration test"
    (home / "bin").mkdir()
    (home / "bin" / agent).symlink_to(path)
    (home / "bin" / Path(exe).name).symlink_to(exe)
    (home / "init.lua").touch()
    for file in (".zprofile", ".zshrc"):
        (home / file).write_text(f'export HOME="{home}" PATH="{home}/bin:$PATH"\nunset HISTFILE\n')
    endpoint = f"http://127.0.0.1:{model.server_port}"
    config = home / ("." + agent)
    config.mkdir()
    # A macOS login shell can reset HOME. Pin each agent's config separately.
    env = dict(HOME=str(home), PATH="/usr/bin:/bin", LANG="en_US.UTF-8")
    if agent == "claude":
        env.update(CLAUDE_CONFIG_DIR=str(config), ANTHROPIC_BASE_URL=endpoint,
                   ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
                   DISABLE_AUTOUPDATER="1", DISABLE_TELEMETRY="1", DISABLE_ERROR_REPORTING="1")
        settings = dict(hasCompletedOnboarding=True, theme="dark", lastOnboardingVersion="2.1.348",
                        projects={str(cwd): dict(hasTrustDialogAccepted=True)},
                        customApiKeyResponses=dict(approved=[KEY]))
        (config / ".claude.json").write_text(json.dumps(settings))
        subprocess.run([exe, "skill", "setup", "--agent", "claude", "--json"], check=True,
                       env=env, cwd=cwd, stdout=subprocess.PIPE, timeout=8)
    elif agent == "pi":
        node = shutil.which("node")
        assert node, "Install Node to run the Pi restart check"
        (home / "bin/node").symlink_to(node)
        config = config / "agent"
        config.mkdir()
        provider = dict(baseUrl=endpoint + "/v1", api="openai-completions", apiKey=KEY,
                        models=[dict(id="fixture")])
        (config / "models.json").write_text(json.dumps(dict(providers={"saurus-test": provider})))
        (config / "settings.json").write_text(json.dumps(dict(radiusIntroShown=True, defaultModel="fixture",
                                                               defaultProvider="saurus-test")))
        env.update(PI_OFFLINE="1")
    else:
        # Codex reports directly. Exercise that path with no hooks installed.
        env.update(CODEX_HOME=str(config))
        (config / "config.toml").write_text(f"""
model_provider = "lab"
model = "gpt-5.4"
check_for_update_on_startup = false
sandbox_mode = "read-only"
[analytics]
enabled = false
[model_providers.lab]
name = "lab"
base_url = "{endpoint}/v1"
wire_api = "responses"
[projects."{cwd}"]
trust_level = "trusted"
""")
    return env


@contextmanager
def watch_resume(lab, session, block, agent, cwd):
    listener = """
    rex.on("terminal.program_resume_changed", function(ctx, ev)
        assert(ctx.block_id == ev.block_id)
        for _, row in ipairs(ev.payload.records) do
            assert(not row.command and not row.reported_command and not row.env and not row.program_path)
            if row.trusted then
                print(ctx.block_id, row.program)
                rex.stop()
            end
        end
    end)
    """
    args = [SAURUS, "-S", lab.address, "--autostart=false", "do", "-s", session,
            "-e", listener, "--fail-fast", "--for=30s"]
    with subprocess.Popen(args, cwd=cwd, env=lab.env, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True) as proc:
        try:
            assert select.select([proc.stderr], [], [], 6)[0] and "listening:" in proc.stderr.readline()
            yield
            out, err = proc.communicate(timeout=5)
            assert not proc.returncode and not err and out.strip() == block + "\t" + agent, (out, err)
        finally:
            if proc.poll() is None:
                proc.terminate()


def check(exe, agent, home, model):
    cwd = home / "work space"
    cwd.mkdir()
    env = prepare(home, cwd, agent, exe, model)
    model.continued = threading.Event()

    def status():
        return json.loads(lab("block", "call", "program_status", "-b", bid))["records"]

    def shell():
        return json.loads(lab("block", "call", "process", "-b", bid))["foreground"]["name"] == "zsh"

    def ready():
        return any(r["state"] == "idle" and r["app"] == ("claude-code" if agent == "claude" else agent) for r in status())

    def turn(text):
        lab("send", "-b", bid, "--submit", text)
        wait_for("completed turn", lambda: any(r["state"] == "done" for r in status()), 12)
        wait_for("trusted resume record", lambda: any(r.get("trusted") for r in record(lab, bid)))
        row, = record(lab, bid)
        cmd = row["command"]
        assert row["cwd"] == str(cwd) and row["rule"] == agent and row["chosen"], row
        assert Path(cmd[0]).name == agent and cmd[1] == {"claude": "--resume", "codex": "resume", "pi": "--session"}[agent]
        assert cmd[3:] == (["--tools", ""] if agent == "claude" else [])
        return row["owner"]["pid"], cmd[2]

    with server(exe, home, profile=env, client=exe) as lab:
        info = json.loads(lab("new", "chat", "--json", "--cwd", str(cwd)))
        bid = info["initial_windows"][0]["block_ids"][0]
        wait_for("initial shell", shell)
        with watch_resume(lab, info["session_id"], bid, agent, cwd):
            lab("send", "-b", bid, "--submit", 'claude --tools ""' if agent == "claude" else agent)
            wait_for("interactive agent", ready, 12)
            if agent == "claude":
                old = wait_for("initial session", lambda: record(lab, bid))[0]["command"][2]
                lab("send", "-b", bid, "--submit", "/clear")
                wait_for("new conversation", lambda: any(r["command"][2] != old for r in record(lab, bid)))
                wait_for("new prompt", ready)
            original, conversation = turn(FIRST)
        if exe == SAURUS:
            def preview():
                return json.loads(lab("server", "status", "--json"))["program_restore"]["records"]

            entry = dict(block_id=bid, session_id=info["session_id"], program=agent, ready=True)
            assert preview() == [entry], preview()
            # Change Lua policy while the agent is still running. Session
            # IDs, commands and retained environment stay out of the UI.
            (home / "init.lua").write_text(f'rex.set("resume.trust.{agent}", false)\n')
            assert not json.loads(lab("config", "reload", "--json"))["diagnostics"]
            assert preview() == [dict(entry, ready=False, reason="no_rule")], preview()
            (home / "init.lua").write_text("")
            assert not json.loads(lab("config", "reload", "--json"))["diagnostics"]
            assert preview() == [entry]
    if exe == SAURUS:
        saved = (home / "state/state.json").read_text()
        assert conversation in saved
        assert all(secret not in saved for secret in (FIRST, ANSWER, KEY, "OSC7577_TOKEN"))
    with server(exe, home, profile=env, client=exe) as lab:
        wait_for("restored agent", ready, 12)
        resumed, new_id = turn(SECOND)
        assert resumed != original and new_id == conversation
        assert model.continued.wait(2), "agent did not send the first exchange with its followup"
        if agent == "pi":
            lab("send-key", "-b", bid, "ctrl+d")
        else:
            lab("send", "-b", bid, "--submit", "/exit")
        wait_for("normal shell after exit", shell)
        wait_for("owner exit", lambda: not record(lab, bid))
    with server(exe, home, profile=env, client=exe) as lab:
        wait_for("shell after another restart", shell)
        lab("send", "-b", bid, "--submit", 'pwd > "$HOME/after-exit"')
        check = home / "after-exit"
        wait_for("working shell", lambda: check.exists() and check.read_text().strip() == str(cwd))
        assert not record(lab, bid)
    print(f"{Path(exe).name} resumed {agent} in the same pane, directory and conversation and honored a deliberate exit.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", action="store_true", help="also run against installed Rex")
    parser.add_argument("--agent", choices=["claude", "codex", "pi"])
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as model:
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            for exe in ([SAURUS, REX] if args.compare else [SAURUS]):
                for agent in ([args.agent] if args.agent else ["claude", "codex", "pi"]):
                    with TemporaryDirectory(dir="/tmp") as tmp:
                        check(exe, agent, Path(tmp).resolve(), model)
        finally:
            model.shutdown()
            thread.join()
