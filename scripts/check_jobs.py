"""Exercise the actual example and Lua result shapes with each client and server."""
from pathlib import Path
import subprocess

from compare import endpoint, ROOT, REX, SAURUS


checks = r'''
local r = assert(rex.exec({"/bin/sh", "-c", "printf yes; exit 3"}, {stderr=false}))
assert(r.ok == false and r.code == 3 and r.stdout == "yes")
assert(r.exit_code == nil and r.output == nil and r.stderr == nil)
assert(r.timed_out == nil and r.truncated == nil)
local p = assert(rex.exec.start({"/bin/cat"},{stdin=true, stdout=function(_) end}))
assert(select("#",p:close_stdin()) == 0)
assert(select("#",p:close_stdin()) == 0)
local value, reason = p:write("closed")
assert(value == nil and reason == "h:write: stdin is closed")
local done = assert(p:wait(3))
assert(done.ok and done.stdout == nil and done.stderr == "")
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
                assert Path(proc.stdout.strip()).resolve() == lab.home.resolve(), (pair, proc.stdout)
                print(f"Lua jobs, stream fields, stdin and session cwd passed with {pair}.")


if __name__ == "__main__":
    main()
