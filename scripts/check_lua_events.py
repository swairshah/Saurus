"""Check Lua event delivery and reloads while callbacks are busy."""

import json
from pathlib import Path
import select
import subprocess
import time

from compare import REX, SAURUS, endpoint
from reverse import bridge

LISTENER = r'''
local seen = 0
local held = false
rex.on("window_label_changed", function(ctx, ev)
  assert(not held, "handler re-entered")
  assert(ctx.origin == "event" and ctx.session_id == rex.session_id)
  if ev.label == "begin" then
    held = true
    print("busy")
    local r = assert(rex.exec({"/bin/sh", "-c",
      'while [ ! -e "$1" ]; do sleep .02; done', "gate", rex.args.gate}))
    assert(r.ok)
    rex.sleep(.02)
    local first, context = rex.wait("window_label_changed", {label="0"}, 1)
    assert(first and context.session_id == ctx.session_id)
    first.label, first.payload.label = "changed", "changed"
    local matched = assert(rex.wait("window_label_changed", function(row, c)
      assert(c.origin == "event" and tonumber(row.label) > 0)
      return row.label == "3"
    end, 1))
    assert(matched.label == "3")
    local missing, reason = rex.wait("window_label_changed", {label="0"}, .04)
    assert(not missing and reason == "timeout")
    assert(seen == 0)
    held = false
    print("resumed")
  elseif ev.label == "end" then
    print("complete", seen)
    rex.stop()
  else
    assert(ev.label == tostring(seen) and ev.payload.label == ev.label, ev.label)
    seen = seen + 1
  end
end)
'''


def closed_session(server, client):
    listener = """
    rex.on("block_closed", function(ctx, ev) print("closed", ev.block_id, ev.reason) end)
    rex.on("session_destroyed", function(ctx, ev) print("destroyed", ev.session_id); rex.stop() end)
    """
    with endpoint(server) as lab:
        info = json.loads(lab("new", "work", "--json", "--shell=none", "--", "/bin/cat"))
        sid = info["session_id"]
        bid = info["initial_windows"][0]["block_ids"][0]
        command = [client, "-S", lab.address, "--autostart=false", "do", "-s", sid,
                   "-e", listener, "--fail-fast", "--for=5s"]
        with subprocess.Popen(command, cwd=lab.home, env=lab.env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            assert select.select([proc.stderr], [], [], 5)[0], "Lua listener did not start"
            ready = proc.stderr.readline()
            assert "listening:" in ready, ready
            with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
                send("session.attach", session_id=sid)
                send("session.destroy", session_id=sid)
            out, err = proc.communicate(timeout=6)
            assert not proc.returncode and not err, (out, err)
            assert out.splitlines() == [f"closed\t{bid}\tsession", f"destroyed\t{sid}"], out
        print(f"{Path(client).name} on {Path(server).name} received the pane close before session removal.")


def check(server, client, count=240):
    with endpoint(server) as lab:
        info = json.loads(lab("new", "work", "--json", "--shell=none", "--", "/bin/cat"))
        sid = info["session_id"]
        wid = info["initial_windows"][0]["window_id"]
        gate = lab.home / "resume"
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)

            def title(label):
                send("session.set_window_label", session_id=sid, window_id=wid, label=str(label))

            command = [client, "-S", lab.address, "--autostart=false", "do", "-s", sid,
                       "-e", LISTENER, "--args", json.dumps({"gate": str(gate)}), "--fail-fast", "--for=8s"]
            proc = subprocess.Popen(command, cwd=lab.home, env=lab.env, text=True,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE)

            def line(stream):
                if not select.select([stream], [], [], 5)[0]:
                    raise TimeoutError("no Lua listener output")
                result = stream.readline()
                if not result:
                    raise AssertionError(proc.communicate(timeout=3))
                return result.strip()

            try:
                ready = line(proc.stderr)
                assert "listening:" in ready, ready
                title("begin")
                assert line(proc.stdout) == "busy"
                for index in range(count):
                    title(index)
                gate.touch()
                assert line(proc.stdout) == "resumed"
                title("end")
                out, err = proc.communicate(timeout=5)
                assert not proc.returncode and not err and out == f"complete\t{count}\n", (out, err)
            finally:
                gate.touch()
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
        print(f"{Path(client).name} on {Path(server).name} delivered all {count} callbacks in order.")


def concurrent_jobs(server):
    """Another connection can run Lua while the first waits for a command."""
    with endpoint(server) as lab:
        pane = json.loads(lab("new", "jobs", "--json", "--shell=none", "--", "/bin/cat"))
        sid = pane["session_id"]
        bid, = pane["initial_windows"][0]["block_ids"]
        (lab.home / "init.lua").write_text("local dir = " + json.dumps(str(lab.home)) + r'''
local order = {}
rex.action{name="job", title="Run", run=function(ctx, a)
    order={"start"}
    local argv={"/bin/sh","-c",'touch "$1/ready"; while [ ! -f "$1/go" ]; do sleep .02; done', "gate", dir}
    local options={timeout=4}
    local result
    if a.kind=="stream" then result=assert(rex.exec.start(argv, options)):wait()
    elseif a.kind=="session" then result=assert(rex.exec.session(argv, options))
    else result=assert(rex.exec(argv, options)) end
    assert(result.ok)
    table.insert(order,"done")
    return table.concat(order,",")
end}
rex.action{name="visit", title="Visit", run=function(ctx,a)
    table.insert(order,a.label)
    if a.label=="other" then assert(io.open(dir.."/go","w")):close() end
    return table.concat(order,",")
end}
''')
        lab("config", "reload")
        command = [SAURUS, "-S", lab.address, "--autostart=false"]
        with (bridge(command, lab.env, raw=True) as (send, _),
              bridge(command, lab.env, raw=True) as (other, _)):
            for client in send, other:
                client("session.attach", session_id=sid)
            for kind in ("exec", "stream", "session"):
                ready = lab.home / "ready"
                ready.unlink(missing_ok=True)
                (lab.home / "go").unlink(missing_ok=True)
                job = send.start("client.action", session_id=sid, block_id=bid,
                                 action="job", args={"kind": kind})
                for _ in range(250):
                    if ready.exists():
                        break
                    time.sleep(.01)
                else:
                    raise TimeoutError(f"{kind} job did not start")
                queued = send.start("client.action", session_id=sid, action="visit", args={"label": "same"})
                reply = other("client.action", session_id=sid, action="visit", args={"label": "other"})
                assert reply["result"] == "start,other", reply
                assert send.finish(job)["result"] == "start,other,done"
                result = send.finish(queued)
                assert result["ordered_after"] == job and result["result"] == "start,other,done,same", result
        print(f"{Path(server).name} ran other clients' actions while keeping each connection in order.")


def reload_action(server, valid):
    with endpoint(server) as lab:
        lab("new", "work", "--shell=none", "--", "/bin/cat")
        config = lab.home / "init.lua"
        start = lab.home / "started"
        release = lab.home / "release"
        late = lab.home / "late"
        config.write_text(f'''
local dir = {json.dumps(str(lab.home) + "/")}
rex.action{{name="hold", title="Hold", run=function()
    assert(io.open(dir.."started", "w")):close()
    -- Stay inside the VM. Waiting on a child process would only check
    -- cancellation of that process, not cancellation of Lua execution.
    local deadline = os.clock() + 4
    repeat
        local file = io.open(dir.."release", "r")
        if file then file:close() break end
        assert(os.clock() < deadline, "test did not release handler")
    until false
    assert(io.open(dir.."late", "w")):close()
    return "settled"
end}}
rex.action{{name="who", title="Who", run=function() return "old" end}}
''')
        lab("config", "reload")
        proc = subprocess.Popen([REX, "-S", lab.address, "--autostart=false", "do", "hold"],
                                env=lab.env, cwd=lab.home, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            deadline = time.monotonic() + 3
            while not start.exists() and proc.poll() is None and time.monotonic() < deadline:
                time.sleep(.01)
            assert start.exists(), "action did not start"
            replacement = 'rex.action{name="who", title="Who", run=function() return "new" end}'
            config.write_text(replacement if valid else "syntax ??")
            try:
                lab("config", "reload")
            except ValueError:
                assert not valid
            else:
                assert valid
            release.touch()
            out, err = proc.communicate(timeout=5)
            if valid:
                assert proc.returncode and "reload" in err and not late.exists(), (out, err)
            else:
                assert not proc.returncode and json.loads(out) == "settled" and late.exists(), (out, err)
            assert json.loads(lab("do", "who")) == ("new" if valid else "old")
        finally:
            release.touch()
            if proc.poll() is None:
                proc.kill()
                proc.wait()


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        concurrent_jobs(executable)
        for cli in (REX, SAURUS):
            closed_session(executable, cli)
            check(executable, cli)
        for valid in (True, False):
            reload_action(executable, valid)
        print(f"{Path(executable).name} cancelled a busy action only after a successful reload.")
