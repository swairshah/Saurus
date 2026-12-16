"""Check that real PTY reports reach both Lua clients through the public wire."""
import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, SAURUS

EMIT = r"""
read -r line
printf '\033]9;Build started\007\033]777;notify;Tests;done;2\033\\'
printf '\033]9;4;1;12\007\033]9;4;1;24\007\033]9;4;1;80\007'
sleep .4
printf '\033]9;4;0\007'
exec /bin/cat
"""

WATCH = r"""
local scope={block_id=rex.block_id}
local function receive(name)
  local ev,ctx=rex.wait("terminal."..name,scope,3)
  assert(ev, name..": timeout")
  assert(ev.type=="block_event" and ev.name==name and ctx.block_id==scope.block_id)
  return ev
end
rex.block.call("com.superlogical.terminal","write",{data="start\r"})
local plain=receive("desktop_notification")
local named=receive("desktop_notification")
assert(plain.title=="" and plain.body=="Build started")
assert(named.payload.title=="Tests" and named.body=="done;2")
local first=receive("progress_report")
local last=receive("progress_report")
local ended=receive("progress_report")
assert(first.state=="set" and first.progress==12)
assert(last.state=="set" and last.payload.progress==80)
assert(ended.state=="remove" and ended.progress==nil)
return 1
"""


def check(server):
    with endpoint(server) as lab:
        for i, client in enumerate((REX, SAURUS)):
            name = f"reports-{i}"
            lab("new", name, "--shell=none", "--", "/bin/sh", "-c", EMIT)
            bid = json.loads(lab("block", "ls", "-s", name, "--json"))["blocks"][0]["block_id"]
            result = subprocess.run(
                [client, "-S", lab.address, "--autostart=false", "do", "-s", name, "-b", bid, "-e", WATCH],
                env=lab.env, cwd=lab.home, capture_output=True, text=True, timeout=10,
            )
            assert result.returncode == 0 and result.stdout.strip() == "1", (result.stdout, result.stderr[:500])
            print(f"{Path(client).name} received notifications, progress bursts and removal on {Path(server).name}.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
