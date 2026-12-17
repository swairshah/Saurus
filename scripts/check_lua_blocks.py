"""Compare the same pane handles in CLI scripts and saved actions."""

import json
from pathlib import Path
import subprocess
import time

from compare import endpoint, REX, SAURUS


CHECK = r"""
local pane=assert(rex.block())
assert(type(pane)=="userdata" and getmetatable(pane)=="rex.block_handle")
assert(pane.id==ctx.block_id and pane.session_id==ctx.session_id and tostring(pane)==pane.id)
assert(not pcall(function() pane.id="elsewhere" end))
assert(not pcall(function() pane.session_id="elsewhere" end))
assert(pane[1]==nil and not pcall(rex.block, 42))
local cp=assert(rex.block(pane))
assert(cp==pane and not rawequal(cp,pane))
assert(cp.close==pane.close and cp.event==pane.event and cp.call==pane.call)
assert(rex.block("")==pane and rex.block(pane.id)==pane)
assert(rex.block("main")==pane and rex.block(pane.id:sub(-8))==pane)
local missing,problem=rex.block("elsewhere")
assert(missing==nil and problem:find("no block matches",1,true),problem)
local other=assert(rex.block(other_id))
assert(other~=pane and other.session_id==other_sid and other.id==other_id)
local denied,why=other:process()
assert(not denied and why:find("stream is not attached to session "..other_sid,1,true),why)
local written,problem=other:write{data="wrong-session"}
assert(not written and problem:find("stream is not attached to session "..other_sid,1,true),problem)
-- A handle carries its session. A string and a handle in another field
-- do not. Reusing the argument table preserves a previously filled ID.
local term="com.superlogical.terminal"
local function inspect(args)
  return rex.block.call(term,"process",args)
end
local function disconnected(value,err)
  assert(not value and err:find("stream is not attached to session "..other_sid,1,true),err)
end
-- Raw calls never fill in IDs, even when a handle points to the
-- current pane. A rejected write must leave both terminals alone.
local function rejected(value,err)
  assert(value==nil and type(err)=="string",tostring(value))
end
local raw={block_id=pane}
rejected(rex.call("session.describe_block",raw))
assert(raw.session_id==nil)
rejected(rex.call("session.view",{}))
rejected(rex.session.describe_block{})
rejected(rex.session.describe_block{block_id="main"})
rejected(rex.session.describe_block{block_id=pane,session_id=false})
rejected(rex.session.describe_block{block_id=pane,session_id=""})
rejected(rex.call("block.method",{block_id=pane,method="write",args={data="bad-target\r"}}))
rejected(rex.call(term..".write",{session_id=pane.session_id,args={data="bad-target\r"}}))
local request={block_id=other}
disconnected(rex.session.describe_block(request))
assert(request.session_id==other_sid and request.block_id==other)
local typedRequest={block_id=other}
disconnected(inspect(typedRequest))
assert(typedRequest.session_id==nil and typedRequest.block_id==other)
local scoped={block_id=other.id}
assert(not rex.session.describe_block(scoped) and scoped.session_id==ctx.session_id)
local sibling={block_id=pane,other_block_id=other}
assert(rex.session.describe_block(sibling).block.block_id==pane.id and sibling.session_id==ctx.session_id)
assert(not rex.block.call("wrong.creator","process",{block_id=pane}))
if rex.wait then
  rex.wait("session_created",.01)
else
  assert(rex.session.attach{session_id=other_sid})
end
assert(other:process())
assert(rex.session.describe_block{block_id=other}.block.block_id==other.id)
assert(inspect{block_id=other})
assert(not inspect{block_id=other,session_id=ctx.session_id})
scoped.block_id=other
assert(not rex.session.describe_block(scoped))
assert(rex.call("session.describe_block",{session_id=other_sid,block_id=other}).block.block_id==other.id)
local typed=assert(rex.block(pane,"com.superlogical.terminal"))
assert(typed==pane and typed:process())
assert(not rex.block(pane,"wrong"):process())
assert(not pane:process(42) and not pane:write("bad"))
assert(pane:call("process", {session_id="wrong",block_id="wrong"}))
local ok,err=pcall(pane.process,{})
assert(not ok and tostring(err):find("colon",1,true))
assert(rex.json.decode(rex.json.encode({h=pane})).h==pane.id)
assert(rex.json.decode(rex.json.encode({_handle=true,id="fake"})).id=="fake")
assert(rex.session.describe_block{block_id=pane}.block.block_id==pane.id)
assert(not pcall(pane.event,pane,{}))
assert(not pcall(pane.close,pane,"bad"))
assert(pane:event{type="focus",payload={action="in"}}==true)
assert(pane:event{type="paste",text="from-handle"}==true)
assert(pane:write{data="test"}.bytes_written==4)
assert(rex.block.call(term,"write",{block_id=other,data="explicit-target\r"}))
return "ok"
"""

CLOSE = r"""
local pane=assert(rex.block())
assert(pane:close{undoable_for_secs=3,block_id="wrong",session_id="wrong"}.block_id==pane.id)
assert(not pane:process())
assert(rex.block(pane)==pane and rex.block(pane.id)==pane)
return "ok"
"""

SAVED = r"""
local saved
rex.action{name="save",title="Save",run=function()
 local pane,problem=rex.block("main")
 assert(not pane and problem:find("matches 2 blocks",1,true))
 saved=assert(rex.block())
 return "ok"
end}
rex.action{name="reuse",title="Reuse",run=function(ctx)
 assert(saved.id~=ctx.block_id and saved.session_id==ctx.session_id)
 assert(saved:process())
 return "ok"
end}
rex.action{name="moved",title="Moved",run=function(ctx)
 local result,why=saved:process()
 assert(saved.session_id==ctx.session_id and not result and why:find("block not found: "..saved.id,1,true))
 assert(rex.block(saved.id).session_id~=ctx.session_id)
 return "ok"
end}
"""


def verify(server):
    with endpoint(server) as lab:
        def create(name, label):
            v = json.loads(lab("new", name, "--json", "--shell=none", "--", "/bin/cat"))
            sid, bid = v["session_id"], v["initial_windows"][0]["block_ids"][0]
            lab("block", "rename", bid, label)
            return sid, bid

        sid, bid = create("first", "main")
        other_sid, other_id = create("second", "elsewhere")
        code = f'local other_id,other_sid="{other_id}","{other_sid}"\n' + CHECK
        (lab.home / "init.lua").write_text(
            'rex.action{name="inspect",title="Inspect",run=function(ctx)\n' + code + '\nend}\n' + SAVED
        )
        lab("config", "reload")
        for i, client in enumerate((REX, SAURUS)):
            def check(session, block, *args):
                proc = subprocess.run(
                    [client, "-S", lab.address, "--autostart=false", "do",
                     "-s", session, "-b", block, *args],
                    cwd=lab.home, env=lab.env, text=True, capture_output=True, timeout=8,
                )
                assert proc.returncode == 0 and json.loads(proc.stdout) == "ok", (
                    client, server, args[0], proc.stdout, proc.stderr[:600]
                )

            check(sid, bid, "inspect")
            check(sid, bid, "-e", "local ctx=rex\n" + code)
            for _ in range(100):
                first = lab("capture", "-b", bid, "--trim")
                second = lab("capture", "-b", other_id, "--trim")
                if "explicit-target" in second and "from-handle" in first:
                    break
                time.sleep(.02)
            else:
                raise AssertionError((first, second))
            assert "bad-target" not in first + second and "explicit-target" not in first
            assert "from-handle" not in second and "wrong-session" not in first + second
            check(*create(f"close-{i}", "temporary"), "-e", CLOSE)
            window = json.loads(lab("window", "new", "-s", sid, "extra", "--json",
                                    "--shell=none", "--", "/bin/cat"))
            extra = window["block_ids"][0]
            lab("block", "rename", extra, "main")
            check(sid, extra, "save")
            check(sid, bid, "reuse")
            lab("window", "move", "-s", sid, window["window_id"], "--to", other_sid)
            check(sid, bid, "moved")
            print(Path(client).name, "on", Path(server).name, "passed pane handles, moves and close.")


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        verify(executable)
