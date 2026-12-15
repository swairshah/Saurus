#!/usr/bin/env python3
"""Compare TERM selection and verify SSH -G using only disposable accounts."""
from compare import REX, SAURUS, endpoint
import json
import subprocess
import time
from pathlib import Path
from tempfile import TemporaryDirectory


def term(env, exe, *args):
    return json.loads(subprocess.check_output([exe, "terminfo", *args, "--json"], env=env,
                                              cwd=env["HOME"], timeout=8))


def profile(exe):
    with TemporaryDirectory(prefix="saurus-term.", dir="/tmp") as tmp:
        env = {"HOME":tmp, "PATH":"/usr/bin:/bin"}
        def run(*args):
            return term(env,exe,*args)
        empty = run("status")
        plan = run("setup","--dry-run")
        assert not any(Path(tmp).iterdir())
        assert run("host","ls")["hosts"] is None
        change = run("setup","--entry-only")
        entry = run("status")
        assert Path(entry["entry"]).is_relative_to(tmp)
        assert not (Path(tmp)/".ssh").exists()
        again = run("setup","--entry-only")
        return (empty["term"],empty["guard_file_state"],empty["ssh_supports_setenv"],
                entry["term"],entry["auto_reason"],plan["entry"]["status"],plan["include"]["status"],
                plan["guard"]["status"],change["entry"]["status"],again["entry"]["status"])


assert profile(SAURUS) == profile(REX)

with endpoint(SAURUS) as call:
    config = call.home/".ssh/config"
    config.parent.mkdir(mode=0o700)
    previous = b"Host *\n  ServerAliveInterval 45\n"
    config.write_bytes(previous)
    config.chmod(0o600)
    env = {**call.env, "PATH":"/usr/bin:/bin"}
    def run(*args):
        return term(env,SAURUS,*args)

    def forwarded(name, expected=True, terminal="xterm-saurus"):
        result = subprocess.check_output(["ssh","-G","-T","-F",str(config),name],
                                         env={**env, "TERM":terminal}, timeout=4)
        assert b"serveraliveinterval 45" in result
        assert (b"TERM=xterm-256color" in result) == expected

    call("new","lab","--shell=none","--","/bin/cat")
    def pane(expected):
        info = json.loads(call("run","-s","lab","--shell=none","--keep-open","--json",
                               "--","/bin/sh","-c",'printf "<%s>" "$TERM"'))
        for _ in range(30):
            value = call("capture","-b",info["block_ids"][0],"--trim").strip()
            if value:
                break
            time.sleep(0.02)
        assert value == "<"+expected+">",value

    pane("xterm-256color")
    run("setup","--entry-only")
    pane("xterm-256color")
    setup = run("setup")
    pane("xterm-saurus")
    assert run("status")["term"] == "xterm-saurus"
    assert term({**env,"SAURUS_TERM":"vt100"},SAURUS,"status")["term"] == "vt100"
    assert run("setup")["include"]["status"] == "already first"
    assert config.stat().st_mode & 0o777 == 0o600
    forwarded("ordinary.invalid")
    forwarded("ordinary.invalid", False, "vt100")
    hosts = Path(run("status")["hosts_file"])
    hosts.write_text("special.invalid\n")
    run("setup")
    forwarded("SPECIAL.invalid", False)
    forwarded("prefix.special.invalid")
    run("host","forget","SPECIAL.invalid")
    forwarded("special.invalid")
    entry = Path(run("status")["entry"])
    assert b"colors#256" in subprocess.check_output(["infocmp","-x","-A",str(call.home/".terminfo"),
                                                  "xterm-saurus"],env=env)
    run("remove","--dry-run")
    forwarded("ordinary.invalid")
    run("remove")
    pane("xterm-256color")
    assert entry.exists() and config.read_bytes()==previous
    assert run("remove")["guard"]["status"]=="absent"
    assert not Path(setup["guard"]["path"]).exists()
print("Terminfo matched initial and entry-only Rex behavior. PTY changes, SSH fallback, host exceptions and restoration passed.")
