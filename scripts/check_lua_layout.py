"""Check Lua layout constructors and the actual panes they create."""
import json
from pathlib import Path
import subprocess

from compare import endpoint, REX, SAURUS

LAYOUT = r"""
local layout = rex.layout
local function expect(index, reason, fn, ...)
 local ok,msg = pcall(fn, ...)
 assert(not ok and msg:find("bad argument #"..index,1,true) and msg:find(reason,1,true),tostring(msg))
end
expect(1,"table expected, got string",layout.block,"shell")
expect(1,"number expected, got table",layout.horizontal,{},{},{})
expect(2,"table expected, got nil",layout.vertical,0.25)
expect(3,"table expected, got boolean",layout.horizontal,0.5,{},false)
local function spec(label)
 return {flavor="com.superlogical.terminal.shell",label=label,options={shell="none",command={"/bin/cat"}}}
end
local pane=spec("First")
local editor=layout.block(pane)
local function reject(method, params, reason)
 local result,err = method(params)
 assert(result==nil and err:find(reason,1,true),tostring(err))
end
reject(rex.session.new_window,{},"layout is required")
reject(rex.session.new_window,{layout=layout.block{}},"flavor is required")
reject(rex.session.new_block,{},'["flavor"]')
reject(rex.session.new_split,{layout=editor},'["direction" "side"]')
reject(rex.session.new_layer,{layout=editor},'["bounds"]')
local right=layout.vertical("0.6",layout.block(spec("Test")),layout.block(spec("Log")))
local tree=layout.horizontal("0.7",editor,right)
assert(tree.split.before==editor and tree.split.after==right and editor.block==pane)
assert(right.split.ratio==0.6 and tree.split.ratio==0.7)
pane.label="Editor"
local tab=assert(rex.session.new_window{window_label="Work",layout=tree,focus=true})
return tab.window_id
"""


def check(server):
    with endpoint(server) as lab:
        lab("new", "lab", "--shell=none", "--", "/bin/cat")
        (lab.home / "init.lua").write_text(
            'rex.action{name="work",title="Work",run=function(ctx)\n' + LAYOUT + '\nend}')
        lab("config", "reload")
        for exe in (REX, SAURUS):
            for args in (["-e", LAYOUT], ["work"]):
                command = [exe, "-S", lab.address, "--autostart=false", "do", "-s", "lab", *args]
                wid = json.loads(subprocess.check_output(command, env=lab.env, cwd=lab.home, timeout=8))
                windows = json.loads(lab("session", "inspect", "lab", "--json"))["windows"]
                layer = next(w for w in windows if w["window_id"] == wid)["layers"][0]
                left = layer["layout"]["split"]
                right = left["after"]["split"]
                assert (left["direction"], left["ratio"]) == ("horizontal", .7)
                assert (right["direction"], right["ratio"]) == ("vertical", .6)
                labels = {b["block_id"]: b["label"] for b in layer["blocks"]}
                leaves = [left["before"], right["before"], right["after"]]
                assert [labels[node["block_id"]] for node in leaves] == ["Editor", "Test", "Log"]
            print(f"{Path(exe).name} on {Path(server).name} passed layout errors and nested split creation.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
