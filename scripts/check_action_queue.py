"""Run queued Lua commands from both CLIs and the Mac keyboard and automation paths."""

from contextlib import ExitStack
import json
from pathlib import Path
import subprocess
import sys
import time

from check_input import COLLECT
from check_remote_latency import delayed
from compare import endpoint, REX, ROOT, SAURUS
from reverse import bridge


CONFIG = """
rex.action{name="queue_demo", title="Send to two tabs", run=function()
    local args={index=2}
    rex.client.queue("client.tab.goto",args)
    args.index=1
    rex.client.queue("pane.send_key",{key="b"})
    rex.client.queue("client.tab.next")
    rex.client.queue("pane.send_key",{key="c"})
    return "sent"
end}
rex.bind("cmd+p>e","queue_demo")
"""

PICKER = """
rex.action{name="queue_demo", title="Send to remote tabs", run=function(ctx)
    assert(ctx.server == "Project")
    local tabs = assert(rex.session.view{}).windows
    local picked = rex.ui.pick{title="Choose a tab", items={
        {id=tabs[2].window_id, title="Second"},
        {id="fail", title="Abort"},
    }}
    if not picked then return end
    if picked == "fail" then
        rex.client.queue("pane.send_key", {key="x"})
        error("Discard this queue")
    end
    local function select(id)
        rex.client.queue("session.select", {session_id=ctx.session_id, window_id=id})
    end
    select(picked)
    rex.client.queue("pane.send_key", {key="b"})
    select(tabs[3].window_id)
    rex.client.queue("pane.send_key", {key="c"})
    select(tabs[1].window_id)
end}
rex.bind("cmd+p>e","queue_demo")
"""

COMMANDS = [
    ("client.tab.goto", {"index": 2}),
    ("pane.send_key", {"key": "b"}),
    ("client.tab.next", None),
    ("pane.send_key", {"key": "c"}),
]

PANES = """
rex.action{name="queue_panes", title="Send to both panes", run=function()
    rex.client.queue("pane.focus.right")
    rex.client.queue("pane.send_key",{key="r"})
    rex.client.queue("pane.focus_next")
    rex.client.queue("pane.send_key",{key="l"})
    rex.client.queue("pane.focus_previous")
    rex.client.queue("pane.send_key",{key="p"})
    rex.client.queue("pane.focus",{direction="left",wrap=false})
    rex.client.queue("pane.send_key",{key="a"})
    -- Already at the edge. No new snapshot is needed for this move.
    rex.client.queue("pane.focus",{direction="left",wrap=false})
    rex.client.queue("pane.send_key",{key="z"})
end}
"""


def clients(server):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text(CONFIG)
        lab("config", "reload")
        flags = ["-S", lab.address, "--autostart=false"]
        cmd = [SAURUS, *flags]

        def require_target(cli):
            no_target = subprocess.run([cli, *flags, "do", "queue_demo"], cwd=lab.home, env=lab.env,
                                       capture_output=True, text=True, timeout=6)
            assert no_target.returncode == 1 and json.loads(no_target.stdout) == "sent", no_target
            assert "4 client actions were not delivered: no client is targeted. Use -C." in no_target.stderr

        for cli in (REX, SAURUS):
            require_target(cli)
        with bridge(cmd, lab.env) as (app, wait), bridge(cmd, lab.env, raw=True) as (caller, _):
            offered = [{"name": name, "title": name} for name in dict(COMMANDS)]
            app("saurus.subscribe", label="Desk", actions=offered)
            wait(lambda m: m["type"] == "state")
            target = app("client.list", kinds=["app"])["clients"][0]["client_id"]
            assert caller("client.inspect", client_id="client:" + target[7:].upper())["client"]["client_id"] == target

            def is_request(m):
                return m["type"] == "perform" or (m["type"] == "event" and
                       m["payload"]["type"] == "client_perform_requested")

            def barrier(desktop=app, receive=wait):
                key = desktop.start("server.version")
                event = receive(lambda m: is_request(m) or (m["type"] == "response" and m["id"] == key))
                assert event["type"] == "response", event

            # Raw client.action returns a queue to the caller. Even a single
            # connected desktop must not also receive unsolicited commands.
            result = caller("client.action", action="queue_demo")
            assert [(item["action"], item.get("args")) for item in result["client_actions"]] == COMMANDS
            caller.finish(caller.start("client.action", action="queue_demo", client_id=target), "bad_request")
            for method in ("client.perform", "client.inspect"):
                params = {"action": "client.tab.next", "timeout_ms": 50} if method == "client.perform" else {}
                caller.finish(caller.start(method, client_id="Desk", **params), "bad_request")
            barrier()

            def check(cli, argv, commands, refuse=False):
                with subprocess.Popen([cli, *flags, "do", *argv], cwd=lab.home, env=lab.env, text=True,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
                    try:
                        for index, (action, args) in enumerate(commands):
                            msg = wait(is_request)
                            assert msg["type"] == "event", msg
                            event = msg["payload"]["payload"]
                            assert (event["action"], event.get("args")) == (action, args), event
                            assert event["origin"] == "cli" and event["requester"]["client_id"] != target
                            if refuse and index == 1:
                                app("client.reply", call_id=event["call_id"],
                                    error={"code": "refused", "message": "Declined"})
                                break
                            app("client.reply", call_id=event["call_id"], result=None)
                        out, err = proc.communicate(timeout=4)
                        assert proc.returncode == int(refuse), (argv, out, err)
                        if refuse:
                            assert json.loads(out) == "sent" and "client action 2 of 4, pane.send_key, failed: Declined" in err
                        else:
                            assert not err, err
                        barrier()
                    finally:
                        if proc.poll() is None:
                            proc.kill()

            for cli in (REX, SAURUS):
                check(cli, ["queue_demo"], COMMANDS)
                check(cli, ["-C", "Desk", "-e", 'assert(rex.invoke("queue_demo"))'], COMMANDS)
                check(cli, ["-e", 'rex.client.queue("client.tab.next")'], [COMMANDS[2]])
                check(cli, ["-C", "Desk", "queue_demo"], COMMANDS, refuse=True)
                print(f"{Path(cli).name} on {Path(server).name} delivered once, in order, stopping on refusal.")
            with bridge(cmd, lab.env) as (other, receive):
                other("saurus.subscribe", label="Elsewhere", actions=offered)
                receive(lambda m: m["type"] == "state")
                for cli in (REX, SAURUS):
                    require_target(cli)
                    barrier()
                    barrier(other, receive)
                    check(cli, ["-C", "Desk", "queue_demo"], COMMANDS)
                    barrier(other, receive)
                print("Only the selected desktop received commands with two clients connected.")


def mac(server, destination=None):
    with ExitStack() as stack:
        lab = stack.enter_context(endpoint(server))
        target = lab
        env = dict(lab.env, SAURUS_QUEUE_ADDRESS=lab.address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        if destination:
            target = stack.enter_context(endpoint(destination))
            env["SAURUS_QUEUE_REMOTE"] = stack.enter_context(delayed(target, .120))
            lab("new", "Local", "--shell=none", "--", sys.executable, "-c", COLLECT, str(lab.home / "local"), "plain")
        (lab.home / "init.lua").write_text((PICKER if destination else CONFIG) + PANES)
        lab("config", "reload")
        outputs = [target.home / name for name in ("first", "second", "third")]
        for i, path in enumerate(outputs):
            args = ["window", "new", path.name, "-s", "lab"] if i else ["new", "lab"]
            target(*args, "--shell=none", "--", sys.executable, "-c", COLLECT, str(path), "plain")
        left = json.loads(target("session", "inspect", "lab", "--json"))["windows"][0]["focused_block_id"]
        outputs.append(target.home / "right")
        target("split", "-b", left, "--split", "right", "--shell=none", "--",
               sys.executable, "-c", COLLECT, str(outputs[-1]), "plain")
        target("focus", left)
        for _ in range(150):
            if all(path.exists() for path in outputs):
                break
            time.sleep(.02)
        else:
            raise TimeoutError("terminal collectors did not start")
        env["SAURUS_QUEUE_LAB"] = str(target.home)
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopLuaActionQueue"],
                             env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             timeout=45)
        assert run.returncode == 0 and "desktopLuaActionQueue() passed" in run.stdout, run.stdout[-1500:]
        assert [path.read_bytes() for path in outputs] == [b"alaz", b"bb", b"cc", b"rp"]
        if destination:
            assert (lab.home / "local").read_bytes() == b""
            print(f"{Path(server).name} → {Path(destination).name} picker, cancel, error and ordered keys at 120 ms RTT.")
        else:
            print(f"Mac on {Path(server).name} sent the keys once each via ⌘P E and automation.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        clients(server)
        mac(server)
        for destination in (REX, SAURUS):
            mac(server, destination)
