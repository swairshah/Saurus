"""Compare Lua method lookup in scripts and saved actions on both servers."""

import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, SAURUS


CHECK = r"""
local function typo(group,name,hint)
  local f=rex[group][name]
  assert(type(f)=="function")
  local ok,err=pcall(f,group=="client" and {client_id="self"} or {})
  local wanted=group.."."..name..": no such method"
  if hint then wanted=wanted..". Did you mean "..hint.."?" end
  assert(not ok and tostring(err):sub(-#wanted)==wanted,tostring(err).." expected "..wanted)
end
typo("session","new_spilt","new_split")
typo("session","list_clint","list_clients")
typo("session","veiw","view")
typo("session","viexx")
typo("session","no_such_operation")
typo("session","attachx",script and "attach")
typo("client","preform","perform")
typo("client","undo_clos","undo_close")
typo("client","queuee")
-- Raw calls return an error value. A valid name with invalid arguments
-- also returns an error value, even when there's no current session.
local ok,v,e=pcall(rex.call,"session.new_spilt",{})
assert(ok and v==nil and e:find('no handler for method "session.new_spilt"',1,true),tostring(e or v))
ok,v,e=pcall(rex.session.new_split,{})
assert(ok and v==nil and type(e)=="string",tostring(e or v))
return "checked"
"""


def verify(server):
    with endpoint(server) as lab:
        def check(client, *args):
            result = subprocess.run(
                [client, "-S", lab.address, "--autostart=false", "do", *args],
                env=lab.env, cwd=lab.home, capture_output=True, text=True, timeout=6,
            )
            assert result.returncode == 0, (client, server, result.stderr)
            assert json.loads(result.stdout) == "checked", result.stdout

        for cli in (REX, SAURUS):
            check(cli, "-e", "local script=true\n" + CHECK)
        session = json.loads(lab("new", "main", "--shell=none", "--json", "--", "/bin/cat"))
        (lab.home / "init.lua").write_text(
            'rex.action{name="methods",title="Methods",run=function(ctx)\nlocal script=false\n'
            + CHECK + '\nend}\n'
        )
        lab("config", "reload")
        for cli in (REX, SAURUS):
            check(cli, "-s", session["session_id"], "methods")
            print(Path(cli).name, "on", Path(server).name, "passed Lua method lookup and errors.")


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        verify(executable)
