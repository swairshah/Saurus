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


def check(server):
    with endpoint(server) as lab:
        lab("new", "jobs", "--shell=none", "--", "/bin/cat")
        config = 'rex.action{name="callbacks",title="Job callbacks",run=function()\n' + ERRORS + 'return 42 end}'
        (lab.home / "init.lua").write_text(config)
        lab("config", "reload")
        for cli in (REX, SAURUS):
            prefix = [cli, "-S", lab.address, "--autostart=false", "do", "-s", "jobs"]
            for args in (["callbacks"], ["-e", ERRORS + "print(42)"]):
                result = subprocess.run([*prefix, *args], cwd=lab.home, env=lab.env,
                                        capture_output=True, text=True, timeout=12)
                assert result.returncode == 0 and result.stdout.strip() == "42", (
                    cli, server, args[0], result.stdout, result.stderr)
            print(f"{Path(cli).name} on {Path(server).name} recovered from both callback failures.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        check(binary)
