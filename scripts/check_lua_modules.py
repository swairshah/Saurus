"""Check how Rex and Saurus load Lua modules, independent of the caller's directory."""
import json
from pathlib import Path
import subprocess
from unittest.mock import patch

from compare import REX, SAURUS, endpoint


# The helper is resolved once per VM. An action can lazily load more files
# after the original script has returned, even from a different directory.
ENTRY = '''
assert(_context == nil and _keys == nil and _rpc == nil)
_context, _keys, _rpc = "plugin context", {"key"}, "custom"
local first = require("helper")
local function describe()
  assert(first == require("helper"))
  local nested = require("group.name")
  assert(not pcall(require, "ambient"))
  return {root=first.name, nested=nested, path=package.path, source=first.source}
end
rex.action{name="describe",title="Describe",run=function()
  assert(_context == "plugin context" and _keys[1] == "key" and _rpc == "custom")
  assert(require("lazy") == first.name)
  return describe()
end}
return describe()
'''

INLINE = '''
assert(_script_log == nil and _end_script == nil and _drain == nil)
_drain = 42
local ok, why = pcall(require, "helper")
assert(not ok and why:find("package.path is empty",1,true))
assert(not pcall(require, "ambient"))
package.preload.local_value = function() return "preloaded" end
local default = package.path
package.path = "./?.lua"
return {path=default, name=require("helper").name, extra=require("local_value")}
'''


def write_tree(root, label):
    (root / "group/name").mkdir(parents=True)
    (root / "group/name/init.lua").write_text('return require("helper").name .. "-nested"')
    (root / "helper").mkdir()
    (root / "helper/init.lua").write_text('error("file helper.lua must take precedence")')
    (root / "helper.lua").write_text(
        'return {name="' + label + '", source=debug.getinfo(1, "S").source}')
    (root / "lazy.lua").write_text('return "' + label + '"')
    (root / "init.lua").write_text(ENTRY)


def expected(root, label):
    return dict(root=label, nested=label + "-nested", path=f"{root}/?.lua;{root}/?/init.lua",
                source=str(root / "helper.lua"))


def check(server):
    with patch.dict("os.environ", LUA_PATH="./inherited/?.lua"), endpoint(server) as lab:
        cwd, suite = lab.home / "caller", lab.home / "script suite"
        write_tree(lab.home, "config")
        write_tree(suite, "file")
        write_tree(cwd, "cwd")
        for folder in (lab.home, cwd):
            (folder / "inherited").mkdir()
            (folder / "inherited/ambient.lua").write_text("return true")
        (cwd / "link.lua").symlink_to(suite / "init.lua")
        lab("new", "demo", "--shell=none", "--", "/bin/cat")
        lab("config", "reload", "--json")

        for client in (REX, SAURUS):
            def run(*args, data=""):
                output = subprocess.check_output(
                    [client, "-S", lab.address, "--autostart=false", *args],
                    env=lab.env, cwd=cwd, input=data, text=True, timeout=12)
                return json.loads(output)

            config = run("config", "check", str(suite / "init.lua"), "--json")
            assert config["actions"][0]["name"] == "describe" and not config["diagnostics"]
            assert run("do", "describe") == expected(lab.home, "config")
            assert run("do", str(suite / "init.lua")) == expected(suite, "file")
            relative = "../script suite/init.lua"
            assert run("do", relative, "--action", "describe") == expected(suite.resolve(), "file")
            assert run("do", "link.lua") == expected(cwd.resolve(), "cwd")
            inline = dict(path="", name="cwd", extra="preloaded")
            assert run("do", "-e", INLINE) == inline
            assert run("do", "-", data=INLINE) == inline
            print(Path(client).name, "on", Path(server).name,
                  "passed file, action, symlink, config, stdin and inline module checks.")


if __name__ == "__main__":
    for executable in (REX, SAURUS):
        check(executable)
