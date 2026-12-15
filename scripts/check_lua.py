#!/usr/bin/env python3
"""Compare Lua value handling, logs, and recoverable setting errors."""
from compare import endpoint, REX, SAURUS
import json
from pathlib import Path
import subprocess

PROGRAM = r'''
local x = rex.json.decode("[1,null,3]")
print(#x, x[2])
print(rex.json.encode({}))
print(rex.json.encode({1,2,3}))
print(rex.json.encode({["1"]="a",["2"]="b"}))
print(rex.json.encode({x="<tag>"}))
local bad = {}
bad.self = bad
for _,value in ipairs({bad,function()end}) do
 local text,err = rex.json.encode(value)
 print(text==nil,type(err))
end
rex.log("hello")
rex.log("debug","trace")
rex.log("warn","careful")
rex.log("error","err")
print(pcall(function() assert(not pcall(rex.log, "bad", "hi")) end))
'''
CONFIG = '''rex.set("resume.defaults","bad")
rex.set("resume.trust.codex",false)
rex.action{name="working",title="Test",category="App",run=function() return 93 end}
rex.bind("ctrl+g","working")
'''


def probe(exe):
    with endpoint(exe) as test:
        def cli(*args, local=False, invalid=False):
            flags = [] if local else ["-S", test.address, "--autostart=false"]
            p = subprocess.run([exe, *flags, *args], env=test.env, cwd=test.home,
                               text=True, capture_output=True, timeout=6)
            assert p.returncode == int(invalid), (args[0], p.stderr[:240])
            return p.stdout, p.stderr

        cli("new", "example", "--shell=none", "--", "/bin/cat")
        out, err = cli("do", "-s", "example", "-e", PROGRAM)
        assert err.splitlines() == ["info: hello", "warn: careful", "error: err"], err[:250]
        assert out.count("true\tstring") == 2, out[:300]
        file = test.home / "init.lua"
        file.write_text(CONFIG)
        report = json.loads(cli("config", "check", str(file), "--json",
                                local=True, invalid=True)[0])
        fields = ("bindings", "removals", "modes", "actions", "removed_settings",
                  "settings_incomplete", "diagnostics")
        result = {k: report[k] for k in fields}
        assert not result["settings_incomplete"]
        assert result["diagnostics"][0]["source"] == "init.lua:1"
        reload = json.loads(cli("config", "reload", "--json", invalid=True)[0])
        assert reload["diagnostics"] == result["diagnostics"]
        assert cli("do", "-s", "example", "working")[0].strip() == "93"
        print(Path(exe).name, "passed JSON, logging, diagnostics and partial config reload.")
        return out, err, result


if __name__ == "__main__":
    native, reference = probe(SAURUS), probe(REX)
    assert native == reference, (native, reference)
    print("Lua output streams, settings metadata and source locations matched.")
