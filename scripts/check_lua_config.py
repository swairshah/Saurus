"""Compare Lua declaration recovery, shortcuts and binding diagnostics on private servers."""
import json
from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint
from reverse import bridge


CONFIG = """local n=0
rex.mode("root")
rex.bind("bad mode/x","bad")
rex.bind("cmd+p>invalid","bad")
rex.bind("s","test",42)
rex.unbind({mode="resize",key="bad"})
rex.bindings{mode="UPPER"}
rex.set(false,"invalid")
rex.action{name="test",title="Good",args={word="string"},run=function(ctx,args)return args.word end}
rex.action{name="test",title="Broken",category=4,run=function()return "replaced" end}
rex.action{name="bad",title="Invalid",repeats="yes",run=function()end}
rex.action{name="invalid",title="Ignored",keywords={"bad"},run=function()end}
rex.mode("move",{exclusive=true})
rex.bind("move/k","test",{word="up"})
rex.unbind("move/j")
local args={word="first"}
rex.bind("cmd+x","test",args)
args.word="second"
rex.bind("cmd+x","test",args)
local a,b=rex.bindings{key="Command+X"},rex.bindings{key="cmd+x"}
assert(a[1].source:match("init.lua:17$"))
assert(a[1].args.word=="first" and b[2].args.word=="second")
a[1].args.word="mutated"
a[1].key="cmd+y"
assert(b[1].args.word=="first")
assert(rex.unbind(a[1])==1 and rex.unbind(b[1])==0)
local modes=rex.modes()
modes[1].exclusive=false
assert(rex.modes()[1].exclusive)
rex.bind("cmd+p>j>a>b>c>d",function(ctx,ev)
  assert(table.concat(ev.prefix,">")=="cmd+p>j>a>b>c" and ev.keybinding=="d")
  n=n+1
  return true
end)
rex.action{name="calls",title="Calls",run=function()return n end}
rex.bind("ctrl+/","test",{word="slash"})
rex.bind("ctrl+/","test",{word="slash"})
rex.bind("a","test")
rex.bind("b","test",{word=1})
rex.bind("c","test",{word="ok",extra="oops"})
rex.bind("d","com.superlogical.terminal.input",{})
local schema={type="object",properties={value={type="string"}}}
rex.action{name="schema",title="Schema",args=schema,repeats=false,category="",run=function()end}
schema.properties.value.type="integer"
rex.action{name="schema",title="Invalid schema",args={type="object",x=function()end},run=function()end}
rex.action{name="bad-name"}
rex.action{name="bad",category=42,run=1}
rex.action{name="bad",run=1,category=42}
rex.action{name="bad",args=42}
rex.action{name="bad",run=""}
rex.action{name="bad",run=function()end}
"""


def check_failed_load(server, lab):
    fixture = lab.home / "partial.lua"
    reports = []
    for code in ("""rex.action{name="demo",title="Demo",run=function() end}
rex.bind("ctrl+d","demo")
rex.set("resume.defaults",false)
error("failed: too\\n many rows")""", "syntax error"):
        fixture.write_text(code)
        run = subprocess.run([server, "config", "check", str(fixture), "--json"],
                             env=lab.env, cwd=lab.home, text=True, capture_output=True, timeout=10)
        report = json.loads(run.stdout)
        assert run.returncode == 1 and report["settings_incomplete"], report
        assert report["actions"] == [] and report["diagnostics"][0]["source"].startswith("partial.lua:")
        reports.append({k: report[k] for k in ("bindings", "actions", "settings", "diagnostics")})
    return reports


def check(server):
    with endpoint(server) as lab:
        failures = check_failed_load(server, lab)
        path = lab.home / "init.lua"
        path.write_text(CONFIG)
        report = subprocess.run([server, "config", "check", str(path), "--json"], env=lab.env,
                                cwd=lab.home, text=True, capture_output=True, timeout=10)
        assert report.returncode == 1, report.stderr
        parsed = json.loads(report.stdout)
        assert not parsed["settings_incomplete"], parsed["diagnostics"]
        lines = [int(row["source"].split(":")[-1]) for row in parsed["diagnostics"]]
        assert lines == [2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 26, 45, 46, 47, 48, 49, 50, 51], parsed["diagnostics"]

        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cmd, lab.env, raw=True) as (call, _):
            sid = json.loads(lab("new", "test", "--shell=none", "--json", "--", "/bin/cat"))["session_id"]
            call("session.attach", session_id=sid)
            reload = call("server.config_reload")
            assert parsed["diagnostics"] == reload["diagnostics"], reload
            result = call("client.keymap", server_actions="configured", actions=[{"name": "client.demo"}])
            warnings = [d for d in result["diagnostics"] if d["severity"] == "warning"]
            assert {v.get("key") for v in warnings} == {"ctrl+/", "a", "b", "c", "d"}, warnings
            assert result["modes"] == [{"name": "move", "exclusive": True, "blocked": [["j"]]}]
            key = next(b for b in result["bindings"] if b["keys"] == ["cmd+x"])
            assert call("client.action", action=key["action"], args=key["args"])["result"] == "second"
            assert call("client.key", session_id=sid, key={"key": "key_d", "action": "press"},
                        prefix=["cmd+p", "j", "a", "b", "c"])["handled"]
            assert call("client.action", action="calls")["result"] == 1
            print(Path(server).name, "kept valid shortcuts, binding snapshots and six-stroke dispatch.")
            result.pop("config")
            return ({k: parsed[k] for k in ["actions", "bindings", "removals", "modes", "diagnostics"]},
                    result, {"failed_loads": failures})


if __name__ == "__main__":
    reference, current = check(REX), check(SAURUS)
    for expected, actual in zip(reference, current):
        for field in sorted(expected.keys() | actual.keys()):
            assert expected.get(field) == actual.get(field), (field, expected.get(field), actual.get(field))
    print("Config reports, client keymaps and argument warnings matched.")
