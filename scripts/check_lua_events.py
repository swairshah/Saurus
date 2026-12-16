"""Keep Lua callbacks busy while a second client sends a numbered burst."""

import json
from pathlib import Path
import select
import subprocess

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


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        for cli in (REX, SAURUS):
            check(executable, cli)
