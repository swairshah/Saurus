"""Compare asynchronous command callbacks in Lua scripts and named actions."""

from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint

ERRORS = r'''
local function failures()
  for _,stream in ipairs({"stdout","stderr"}) do
    local calls = 0
    local opts = {stdin=true,timeout=4}
    opts[stream] = function(chunk)
      calls = calls + 1
      error("broken consumer")
    end
    local command = stream=="stdout" and "exec cat" or "exec cat >&2"
    local h = assert(rex.exec.start({"/bin/sh","-c",command},opts))
    assert(h:write("one"))
    local pending, why = h:wait(.1)
    assert(not pending and why=="timeout" and h:running())
    assert(h:write("two"))
    h:close_stdin()
    local value, err = h:wait(2)
    assert(value==nil and err:find("rex.exec: "..stream.." callback:",1,true)==1,err)
    assert(err:find("broken consumer",1,true) and calls==1)
    local again, cached = h:wait()
    assert(again==nil and cached==err and calls==1)
    assert(rex.exec({"/bin/echo","after"}).stdout=="after\n")
  end
end
failures()
'''

PIPE = r'''
-- The shell exits now. Its child writes again after the shell's timeout.
local child = assert(rex.exec.start({"/bin/sh","-c",
  'printf first; (sleep .6; printf last) & exit 0'}, {timeout=.3}))
local early,reason = child:wait(.18)
assert(early==nil and reason=="timeout")
assert(not child:running())
local result = assert(child:wait(2))
assert(result.ok and result.code==0 and not result.timed_out)
assert(result.stdout=="firstlast" and result==child:wait())
'''

ORDER = r'''
local seen = ""
local function record(s) seen = seen..s end
local first = assert(rex.exec.start({"/usr/bin/printf","A"}, {stdout=record}))
for i=1,50 do
  if not first:running() then break end
  if cli then rex.sleep(.01) else rex.exec({"/bin/sleep",".01"}) end
end
assert(not first:running())
if cli then
  rex.wait("window_created",.04)
  assert(seen=="")
end
assert(rex.exec({"/bin/sleep",".05"}).ok)
local other = assert(rex.exec.start({"/bin/cat"}, {stdin=true,stdout=record}))
assert(other:write("B"))
other:close_stdin()
assert(other:wait(2).ok)
assert(seen==(cli and "B" or "AB"),seen)
assert(first:wait(2).ok)
assert(seen==(cli and "BA" or "AB"),seen)
local bad = assert(rex.exec.start({"/bin/echo","ignored"}, {
  stdout=function() error("sibling failed") end
}))
local good = assert(rex.exec.start({"/bin/echo","wanted"}, {
  stdout=function(s)
    if not cli then
      local answer,reason=rex.ui.input{title="Invalid from callback",timeout=.2}
      assert(answer==nil and reason=="failed")
    end
    seen=s
  end
}))
assert(good:wait(2).ok and seen=="wanted\n")
local value,reason=bad:wait(2)
assert(value==nil and reason:find("sibling failed",1,true))
assert(seen=="wanted\n")
-- After a failed callback, closures must still share the caller's locals.
seen="same "
record("variable")
assert(seen=="same variable",seen)
'''

SCRIPT = r'''
seen=""
local h = assert(rex.exec.start({"/usr/bin/printf","X"}, {stdout=record}))
local nested = assert(rex.exec.start({"/usr/bin/printf","Y"}, {
  stdout=function(s) record(s); assert(h:wait(2).ok) end
}))
assert(nested:wait(2).ok and seen=="YX",seen)
local echo = assert(rex.exec.start({"/bin/cat"}, {stdin=true,stdout=record,timeout=3}))
assert(echo:write("Z"))
rex.sleep(.06)
assert(echo:write("z"))
echo:close_stdin()
assert(seen=="YX",seen)
local count=0
rex.every(.02,function()
  count=count+1
  assert(count<100,seen)
  if seen=="YXZz" then
    assert(echo:wait(2).ok)
    print(42)
    rex.stop()
  end
end)
'''

STOP = r'''
local h=assert(rex.exec.start({"/bin/echo","ok"}, {stdout=function() rex.stop(4) end}))
h:wait(2)
error("ran after stop")
'''


def check(server):
    with endpoint(server) as lab:
        lab("new", "jobs", "--shell=none", "--", "/bin/cat")
        config = ('rex.action{name="callbacks",title="Job callbacks",run=function()\n'
                  + ERRORS + PIPE + ORDER + 'return 42 end}')
        (lab.home / "init.lua").write_text(config)
        lab("config", "reload")
        for cli in (REX, SAURUS):
            prefix = [cli, "-S", lab.address, "--autostart=false", "do", "-s", "jobs"]
            for args in (["callbacks"], ["-e", "local cli=true\n" + ERRORS + PIPE + ORDER + SCRIPT, "--fail-fast"],
                         ["-e", STOP]):
                result = subprocess.run([*prefix, *args], cwd=lab.home, env=lab.env,
                                        capture_output=True, text=True, timeout=12)
                expected = (4, "") if args[-1] == STOP else (0, "42")
                assert (result.returncode, result.stdout.strip()) == expected, (
                    cli, server, args[0], result.stdout, result.stderr)
            print(f"{Path(cli).name} on {Path(server).name} passed callbacks, inherited pipes, timers and stop.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
