"""Compare local Lua calls, desktop action contexts and CLI-to-server calls."""
import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, SAURUS
from reverse import bridge


ACTIONS = r'''
rex.action{name="inner",title="Inner",run=function(c,a)
  assert(c.extra==nil)
  c.extra="inner"
  a.received=true
  return {origin=c.origin,session=c.session_id,block=c.block_id,host=c.server,
          client=c.client_id~=nil,script=rex.args~=nil},"unused"
end}
rex.action{name="nothing",title="No value",run=function() return nil,"unused" end}
rex.action{name="failure",title="Failure",run=function() error("plugin error") end}
rex.action{name="recurse",title="Recursive",run=function(c,a)
  local ok,value=pcall(rex.invoke,"recurse",{n=a.n+1})
  if ok then return value end
  assert(value:find('recursion limit 16 exceeded invoking "recurse"',1,true),value)
  return a.n
end}
'''

CONFIG = r'''
assert(rex.args==nil and rex.client_id==nil and rex.session_id==nil and rex.block_id==nil)
''' + ACTIONS + r'''
local result
rex.action{name="outer",title="Outer",run=function(c,a)
  assert(rex.args==nil and rex.client_id==nil and rex.session_id==nil and rex.block_id==nil)
  c.extra,c.session_id="outer",nil
  local v,err=rex.invoke("inner",a)
  assert(v and err==nil and a.received and c.extra=="outer")
  assert(select("#",rex.invoke("nothing"))==2)
  local value,warning=rex.invoke("nothing")
  assert(value==nil and warning==nil)
  local _,why=rex.invoke("failure")
  assert(why:find("plugin error",1,true))
  assert(rex.invoke("recurse",{n=0})==15)
  assert(rex.invoke("recurse",{n=0})==15)
  return {outer=c.origin,nested=v}
end}
rex.bind("x",function(c,event)
  local v=assert(rex.invoke("inner"))
  result={outer=c.origin,nested=v}
  return true
end)
rex.action{name="last",title="Last",run=function()return result end}
'''

CHECK = r'''
assert(type(rex.args)=="table" and next(rex.args)==nil)
local _,reason=rex.invoke("inner",3)
assert(reason=="args must be a table, got number",reason)
assert(not pcall(rex.invoke,false))
assert(select("#",rex.invoke("inner"))==2)
local v,err=rex.invoke("inner",{})
assert(v and not err)
local _,why=rex.invoke("failure")
assert(why:find("plugin error",1,true) and not why:find("stack traceback",1,true),why)
return v
'''


def check(server):
    with endpoint(server) as lab:
        root = json.loads(lab("new", "lab", "--json", "--shell=none", "--", "/bin/cat"))
        sid = root["session_id"]
        bid = root["initial_windows"][0]["block_ids"][0]
        (lab.home / "init.lua").write_text(CONFIG)
        lab("config", "reload")
        flags = ["-S", lab.address, "--autostart=false"]
        with bridge([SAURUS, *flags], lab.env) as (send, wait):
            send("saurus.subscribe", label="Action test")
            wait(lambda m: m["type"] == "state")
            target = dict(session_id=sid, block_id=bid)
            nested = dict(origin="script", session=sid, block=bid, client=True, script=False)
            for origin, hosts in [("palette", {}), ("key", {"server": "Studio",
                                   "servers": [{"name": "Studio", "id": "remote"}]})]:
                reply = send("client.action", action="outer", origin=origin, **target, **hosts)
                expected = dict(nested, host="Studio") if hosts else nested
                assert reply["result"] == dict(outer=origin, nested=expected), reply
            assert send("client.key", key={"action": "press", "key": "key_x"}, **target)["handled"]
            last = send("client.action", action="last", **target)
            assert last["result"] == dict(outer="key", nested=dict(nested, client=False)), last
        for cli in (REX, SAURUS):
            subprocess.run([cli, "config", "check", str(lab.home / "init.lua"), "--json"],
                           env=lab.env, cwd=lab.home, stdout=subprocess.PIPE, timeout=6, check=True)
            for local in (False, True):
                code = (ACTIONS if local else "") + CHECK
                result = json.loads(subprocess.check_output(
                    [cli, *flags, "do", "-s", "lab", "-e", code], env=lab.env, cwd=lab.home, timeout=6))
                expected = (dict(origin="script", session=sid, client=False, script=True)
                            if local else dict(origin="api", session=sid, block=bid, client=True, script=False))
                assert result == expected, (result, expected)
            print(f"{Path(cli).name} on {Path(server).name} passed nested Lua actions and contexts.")


if __name__ == "__main__":
    for backend in (REX, SAURUS):
        check(backend)
