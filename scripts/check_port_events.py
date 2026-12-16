"""Exercise terminal.ports_changed with real PTYs on private Rex and Saurus servers."""

import json
from pathlib import Path
import subprocess
import sys
import time

from compare import REX, SAURUS, endpoint

SERVICE = """
import socket, sys
sockets = []
for line in sys.stdin:
    if line.strip() == 'open':
        s = socket.socket()
        s.bind(('127.0.0.1', 0))
        s.listen(1)
        sockets.append(s)
    elif line.strip() == 'close':
        sockets.pop().close()
"""

WATCH = r"""
local target = {block_id=rex.block_id}
local term = "com.superlogical.terminal"
local function step(command, count)
  rex.block.call(term, "write", {data=command.."\r"})
  local ev, ctx = rex.wait("terminal.ports_changed", target, 8)
  assert(ev, "ports_changed timeout on "..command)
  assert(ctx.block_id==target.block_id and ev.block_id==target.block_id)
  assert(ev.session_id==rex.session_id and ctx.session_id==ev.session_id)
  assert(ev.type=="block_event" and ev.name=="ports_changed" and ev.creator_name==term)
  assert(not ev.payload.block_id and not ev.payload.session_id and not ev.payload.creator_name)
  assert(ev.status=="ok" and #ev.ports==count and #ev.payload.ports==count)
  local current = rex.block.call(term, "ports", {})
  assert(#current.ports==count and #ev.processes==(count>0 and 1 or 0))
  local seen = {}
  for _, p in ipairs(ev.ports) do
    assert(p.protocol=="tcp" and p.address=="127.0.0.1" and p.port>0)
    assert(p.pid==ev.processes[1].pid and p.first_seen_at)
    seen[p.port] = p.first_seen_at
  end
  for _, p in ipairs(current.ports) do assert(seen[p.port]==p.first_seen_at) end
  return seen
end
local first = step("open",1)
local both = step("open",2)
local last = step("close",1)
for port,since in pairs(first) do assert(both[port]==since and last[port]==since) end
step("close",0)
return 1
"""


def run(server, client):
    with endpoint(server) as lab:
        created = json.loads(lab("new", "ports", "--json", "--shell=none", "--",
                                 sys.executable, "-u", "-c", SERVICE))
        bid = created["initial_windows"][0]["block_ids"][0]
        start = time.monotonic()
        result = subprocess.run(
            [client, "-S", lab.address, "--autostart=false", "do", "-s", "ports", "-b", bid, "-e", WATCH],
            cwd=lab.home, env=lab.env, capture_output=True, text=True, timeout=40,
        )
        assert result.returncode == 0 and result.stdout.strip() == "1", (
            Path(client).name, Path(server).name, result.stdout, result.stderr[:550])
        print(f"{Path(client).name} on {Path(server).name} received four listener changes "
              f"in {time.monotonic()-start:.2f}s.", flush=True)


def configured_listener():
    """Saurus extension. This version of Rex only runs handlers in scripts."""
    with endpoint(SAURUS) as lab:
        log = lab.home / "received"
        (lab.home / "init.lua").write_text(r"""
rex.on("com.superlogical.terminal.ports_changed", function(ctx, ev)
  assert(ev.source=="session" and ctx.block_id==ev.block_id and ctx.session_id==ev.session_id)
  assert(ev.name=="ports_changed" and ev.status=="ok" and ev.payload.block_id==nil)
  local f=assert(io.open(os.getenv("HOME").."/received", "a"))
  f:write(ctx.block_id.." "..#ev.ports.."\n")
  f:close()
end)
""")
        assert not json.loads(lab("config", "reload", "--json"))["diagnostics"]
        # Start listening after the CLI has disconnected. Keep the PTY open
        # after closing its socket so a second empty snapshot is required.
        script = SERVICE.replace(
            "for line in sys.stdin:", "import time; time.sleep(.8)\nfor line in ('open','close'):"
        ) + "    time.sleep(2)\ninput()"
        created = json.loads(lab("new", "ports", "--json", "--shell=none", "--",
                                 sys.executable, "-u", "-c", script))
        bid = created["initial_windows"][0]["block_ids"][0]
        for _ in range(100):
            if log.exists() and len(log.read_text().splitlines()) >= 2:
                break
            time.sleep(.1)
        assert log.read_text().splitlines() == [bid+" 1", bid+" 0"]
        print("Saurus config received open and close with no client connected.", flush=True)


if __name__ == "__main__":
    for server in (REX, SAURUS):
        for client in (REX, SAURUS):
            run(server, client)
    configured_listener()
