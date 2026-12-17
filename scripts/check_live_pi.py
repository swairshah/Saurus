"""Drive an installed interactive Pi against a private, deterministic loopback model."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import select
import shutil
import subprocess
import threading
import time

from compare import REX, SAURUS, endpoint

NAME = "Saurus integration"


class Model(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/v1/chat/completions" and payload["model"] == "fixture"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.server.requested.set()
        if not self.server.release.wait(15):
            return
        try:
            for delta, reason in [({"role": "assistant", "content": "Finished locally."}, None), ({}, "stop")]:
                data = dict(id="local", object="chat.completion.chunk", created=int(time.time()),
                            model="fixture", choices=[dict(index=0, delta=delta, finish_reason=reason)])
                self.wfile.write(b"data: " + json.dumps(data).encode() + b"\n\n")
            self.wfile.write(b"data: [DONE]\n\n")
        except (ConnectionResetError, BrokenPipeError):
            pass  # The cancellation test deliberately disconnects.


@contextmanager
def interactive_pi(lab, cwd):
    pi, node = shutil.which("pi"), shutil.which("node")
    assert pi and node, "Install Pi and Node to run this optional integration test."
    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as model:
        model.requested = threading.Event()
        model.release = threading.Event()
        config = lab.home / "pi-profile"
        config.mkdir()
        provider = dict(baseUrl=f"http://127.0.0.1:{model.server_port}/v1", api="openai-completions",
                        apiKey="local-only", models=[dict(id="fixture")])
        (config / "models.json").write_text(json.dumps(dict(providers={"saurus-test": provider})))
        (config / "settings.json").write_text(json.dumps(dict(radiusIntroShown=True)))
        # No inherited provider keys, project extensions, agent account, tools,
        # or PI_PROGRAM_STATUS override. Pi must negotiate on its actual PTY.
        args = ["/usr/bin/env", "-i", f"HOME={lab.home}", "SHELL=/bin/zsh", "LANG=en_US.UTF-8",
                "TERM=xterm-256color", f"PATH={Path(node).parent}:/usr/bin:/bin", "PI_OFFLINE=1",
                pi, "--agent-dir", str(config), "--no-approve", "--no-tools", "--no-extensions",
                "--no-skills", "--no-mcp", "--no-session", "--provider", "saurus-test",
                "--model", "fixture", "--name", NAME]
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            info = json.loads(lab("new", "pi-agent", "--json", "--shell=none", "-c", str(cwd), "--", *args))
            bid = info["initial_windows"][0]["block_ids"][0]

            def wait(state):
                end = time.monotonic() + 10
                while time.monotonic() < end:
                    records = json.loads(lab("block", "call", "program_status", "-b", bid))["records"]
                    if len(records) == 1 and records[0].get("app") == "pi" and records[0]["state"] == state:
                        return records[0]
                    time.sleep(.05)
                raise AssertionError((state, records, lab("capture", "-b", bid, "--trim")[-640:]))

            wait("idle")
            yield model, info["session_id"], bid, wait
        finally:
            model.release.set()
            model.shutdown()
            thread.join()


def check(server):
    with endpoint(server) as lab, interactive_pi(lab, lab.home) as (model, sid, bid, wait):
        listener = """
        rex.on("terminal.program_status_changed", function(ctx, ev)
            local record = ev.payload.record
            if record.app ~= "pi" then return end
            assert(ctx.block_id == ev.block_id)
            print(ctx.block_id, record.state)
            if record.state == "idle" then rex.stop() end
        end)
        """
        command = [SAURUS, "-S", lab.address, "--autostart=false", "do", "-s", sid,
                   "-e", listener, "--fail-fast", "--for=30s"]
        with subprocess.Popen(command, cwd=lab.home, env=lab.env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            try:
                assert select.select([proc.stderr], [], [], 6)[0]
                ready = proc.stderr.readline()
                assert "listening:" in ready, ready
                for finish in ("done", "idle"):
                    model.requested.clear()
                    model.release.clear()
                    lab("send", "-b", bid, "--submit", "Use only the local fixture.")
                    assert model.requested.wait(6)
                    assert wait("working").get("msg") == NAME
                    if finish == "done":
                        model.release.set()
                    else:
                        lab("send-key", "-b", bid, "escape")
                    wait(finish)
                out, err = proc.communicate(timeout=5)
                assert not proc.returncode and not err, (out, err)
                expected = [bid + "\t" + state for state in ("working", "done", "working", "idle")]
                assert out.splitlines() == expected, out
            finally:
                if proc.poll() is None:
                    proc.terminate()
        print(f"Interactive Pi on {Path(server).name} reported a complete turn and an interrupted turn to Lua.")


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        check(executable)
