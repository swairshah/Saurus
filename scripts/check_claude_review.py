#!/usr/bin/env python3
"""Exercise a real Claude Code IDE review and restart in a disposable Saurus profile."""

import argparse
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import threading
import time

from check_agent_resume import ANSWER, FIRST, KEY, SECOND, Model, prepare
from check_remote_latency import delayed
from compare import endpoint
from check_resume import ROOT, SAURUS, record, server, wait_for


class ReviewModel(Model):
    """Offer one fixed Write per turn, exclusively inside the test directory."""

    def claude_content(self, data):
        history = json.dumps(data["messages"])
        if any(tool.get("name") == "Write" for tool in data.get("tools", [])):
            for prompt, name in ((SECOND, "two"), (FIRST, "one")):
                tool_id = "toolu_" + name
                if prompt not in history or tool_id in history:
                    continue
                target = self.server.cwd / f"example-{name}.md"
                body = json.dumps(dict(file_path=str(target), content=f"hello {name}\n"))
                self.event("content_block_start", index=0,
                           content_block=dict(type="tool_use", id=tool_id, name="Write", input={}))
                self.event("content_block_delta", index=0,
                           delta=dict(type="input_json_delta", partial_json=body))
                return "tool_use"
        return super().claude_content(data)


def install(stack, home, legacy):
    state = home / "state"
    (state / "rexd/bin").mkdir(parents=True)
    state.chmod(0o700)
    (state / "rexd/bin/rex").symlink_to(SAURUS)
    base = state / "rexd/data/rexd/plugins/tornikegomareli.rex-stack"
    (base / "bin").mkdir(parents=True)
    subprocess.run(["go", "build", "-o", base / "bin/rexstack", "./cmd/rexstack"],
                   cwd=stack, check=True, timeout=120)
    if legacy:
        subprocess.run([ROOT / "scripts/rexstack-legacy.sh", "--install"],
                       env=dict(SAURUS_HOME=str(state), PATH="/usr/bin:/bin"), check=True)
    shutil.copytree(stack / "rex/lua/rexstack", home / "rexstack")
    (home / "rexd.lua").write_text(
        'require("rexstack.ide")({dir=' + json.dumps(str(base)) + ',options={leader="cmd+p"}})\n')
    (home / "init.lua").write_text('require("rexd")\n')


def desktop_turn(remote, source):
    # Deliberately give This Mac no usable rex-stack installation. The only
    # working launcher belongs to the other host, which has its own config.
    with endpoint(SAURUS) as local, delayed(remote, .085) as address:
        (local.home / "init.lua").write_text("""
rex.action{name="rexstack_claude", title="Local Review", run=function() error("wrong host") end}
rex.bind("cmd+p>a", "rexstack_claude")
""")
        local("config", "reload")
        local("new", "Local", "--cwd", str(local.home), "--shell=none", "--", "/bin/cat")
        env = dict(local.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_REVIEW_LOCAL=local.address, SAURUS_REVIEW_REMOTE=address,
                   SAURUS_REVIEW_SOURCE=source, SAURUS_REVIEW_PROMPT=FIRST)
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopRemoteReview"],
                                env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=65)
        assert result.returncode == 0 and "desktopRemoteReview() passed" in result.stdout, result.stdout[-1800:]
        print("⌘P then A opened the remote review. Accepting returned focus to Claude at 85 ms RTT.")


def check(home, stack, model, legacy, desktop):
    model.cwd = cwd = home / "work space"
    cwd.mkdir()
    model.continued = threading.Event()
    env = prepare(home, cwd, "claude", SAURUS, model)
    install(stack, home, legacy)

    def blocks():
        return {p["block_id"]: p.get("label") for p in
                json.loads(lab("block", "ls", "-s", session, "--json"))["blocks"]}

    def status():
        return json.loads(lab("block", "call", "program_status", "-b", agent))["records"]

    def capture(pane):
        return lab("capture", "-b", pane, "--trim")

    def identity():
        row, = wait_for("review restore record", lambda: record(lab, agent))
        assert row["trusted"] and row["owner"]["name"] == "rexstack" and row["cwd"] == str(cwd)
        assert row["command"][:2] == ["claude", "--resume"]
        return row["command"][2], row["owner"]["pid"]

    def turn(prompt, name, key):
        wait_for("Claude ready", lambda: any(r["state"] == "idle" for r in status()), 15)
        target = cwd / f"example-{name}.md"
        lab("send", "-b", agent, "--submit", prompt)
        review = wait_for("review", lambda: next((p for p, label in blocks().items()
                          if p not in (source, agent) and label and target.name in label), None), 15)
        wait_for("diff", lambda: "y accept" in capture(review))
        assert "hello " + name in capture(review) and not target.exists()
        wait_for("permission", lambda: any(r.get("kind") == "permission" for r in status()))
        # rex-stack deliberately ignores keys while the floating pane gains focus.
        time.sleep(1)
        lab("send-key", "-b", review, key)
        wait_for("dismissed review", lambda: set(blocks()) == {source, agent})
        if key == "y":
            wait_for("accepted write", lambda: target.exists() and target.read_text() == f"hello {name}\n")
            wait_for("answer", lambda: ANSWER in capture(agent))
        else:
            wait_for("rejected write", lambda: "Rejected write" in capture(agent))
            assert not target.exists()
        return identity()

    with server(SAURUS, home, profile=env, client=SAURUS) as lab:
        info = json.loads(lab("new", "work", "--cwd", str(cwd), "--json", "--shell=none", "--", "/bin/cat"))
        session = info["session_id"]
        source = info["initial_windows"][0]["block_ids"][0]
        if desktop:
            lab.home = home
            desktop_turn(lab, source)
            agent, = set(blocks()) - {source}
            assert (cwd / "example-one.md").read_text() == "hello one\n"
            conversation, original = identity()
        else:
            agent, = json.loads(lab("do", "-b", source, "rexstack_claude"))["block_ids"]
            conversation, original = turn(FIRST, "one", "y")
        config = home / "init.lua"
        config.write_text('require("rexd")\nrex.set("resume.trust.claude", false)\n')
        lab("config", "reload")
        row, = record(lab, agent)
        assert row.get("untrusted_reason") == "no_rule"
        config.write_text('require("rexd")\n')
        lab("config", "reload")
        assert record(lab, agent)[0]["trusted"]

    snapshot = (home / "state/state.json").read_text()
    assert conversation in snapshot and all(secret not in snapshot for secret in
                                            (FIRST, ANSWER, KEY, "OSC7577_TOKEN", "CLAUDE_CODE_SSE_PORT"))
    with server(SAURUS, home, profile=env, client=SAURUS) as lab:
        restored, pid = turn(SECOND, "two", "n")
        assert conversation == restored and pid != original and model.continued.wait(2)
        lab("send", "-b", agent, "--submit", "/exit")
        wait_for("deliberate exit", lambda: not record(lab, agent))
    print("Claude Review accepted one write, recovered the conversation and IDE, and rejected a second write.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stack", type=Path, help="trusted rex-stack source directory")
    parser.add_argument("--legacy", action="store_true", help="install the legacy Saurus shim")
    parser.add_argument("--desktop", action="store_true", help="drive the first review from the Mac shortcut")
    options = parser.parse_args()
    with TemporaryDirectory(dir="/tmp") as tmp, ThreadingHTTPServer(("127.0.0.1", 0), ReviewModel) as model:
        thread = threading.Thread(target=model.serve_forever, daemon=True)
        thread.start()
        try:
            check(Path(tmp).resolve(), options.stack.resolve(), model, options.legacy, options.desktop)
        finally:
            model.shutdown()
            thread.join()
