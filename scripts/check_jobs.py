"""Exercise the actual example and Lua result shapes with each client and server."""
from pathlib import Path
import subprocess

from compare import endpoint, ROOT, REX, SAURUS


checks = r'''
local r = assert(rex.exec({"/bin/sh", "-c", "printf yes; exit 3"}, {stderr=false}))
assert(r.ok == false and r.code == 3 and r.stdout == "yes")
assert(r.exit_code == nil and r.output == nil and r.stderr == nil)
assert(r.timed_out == nil and r.truncated == nil)
for _, run in ipairs({rex.exec, rex.exec.start, rex.exec.session}) do
    local value, err = run({"/bin/echo", "bad"}, {timeout=0})
    assert(value == nil and err:find("timeout must be more than zero", 1, true))
    value, err = run({"/bin/echo", false})
    assert(value == nil and err:find("argv item 2 must be a string", 1, true))
end
local opts = {future_option=function() error("called") end}
local numeric = assert(rex.exec({"/bin/echo", 42}, opts))
assert(numeric.stdout == "42\n")
local block = assert(rex.session.view{}.windows[1].focused_block_id)
local short = assert(rex.exec.session({"/bin/echo", 1234}, {block={id=block}, max_bytes=3}))
assert(short.truncated and short.output == "123")
local whitespace = assert(rex.exec.session({"/usr/bin/printf", "%s", "word  \n\nnext  \n  \n "}))
assert(whitespace.output == "word\n\nnext\n\n", rex.json.encode(whitespace))
local p = assert(rex.exec.start({"/bin/cat"},{stdin=true, stdout=function(_) end}))
assert(type(p) == "userdata" and type(p.pid) == "number")
assert(not pcall(function() p.pid = 0 end))
assert(not pcall(p.wait, p, -1) and not pcall(p.wait, p, "1"))
assert(not pcall(p.wait, {}))
local pending, why = p:wait(0)
assert(pending == nil and why == "timeout" and p:running())
assert(p:kill(0) and p:write(42))
assert(select("#",p:close_stdin()) == 0)
assert(select("#",p:close_stdin()) == 0)
local value, reason = p:write("closed")
assert(value == nil and reason == "h:write: stdin is closed")
local done = assert(p:wait(3))
assert(done.ok and done.stdout == nil and done.stderr == "")
assert(done == p:wait(0) and not p:running() and p:kill())
local q = assert(rex.exec.start({"/bin/echo", "other"}))
assert(p.wait == q.wait and p.wait(q) == q:wait())
assert(q:wait().stdout == "other\n")
local wrote, err = q:write("no pipe")
assert(wrote == nil and err:find("stdin is not open", 1, true))
local result = run_example()
assert(result.echo == "Saurus\n")
print(result.folder)
'''


def main():
    example = (ROOT / "examples" / "jobs.lua").read_text()
    script = "local function run_example()\n" + example + "\nend\n" + checks
    for server in (SAURUS, REX):
        with endpoint(server) as lab:
            lab("new", "jobs", "--shell=none", "--", "/bin/cat")
            for cli in (SAURUS, REX):
                pair = f"{Path(cli).name} on {Path(server).name}"
                proc = subprocess.run(
                    [cli, "-S", lab.address, "--autostart=false", "do", "-s", "jobs", "-e", script],
                    env=lab.env, cwd=lab.home, capture_output=True, text=True, timeout=15,
                )
                assert proc.returncode == 0, (pair, proc.stderr, proc.stdout)
                line = script[:script.index("local numeric =")].count("\n") + 1
                warning = f'warning -e:{line}: rex.exec: option "future_option"'
                assert warning in proc.stderr and "was ignored" in proc.stderr, (pair, proc.stderr)
                assert Path(proc.stdout.strip()).resolve() == lab.home.resolve(), (pair, proc.stdout)
                print(f"Lua command options, handles, streams and session cwd passed with {pair}.")


if __name__ == "__main__":
    main()
