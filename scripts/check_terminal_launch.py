"""Check real pane directories and local-only startup commands in the Mac client."""

from contextlib import nullcontext
import json
from pathlib import Path
import subprocess
import time

from check_remote_latency import delayed
from compare import ROOT, SAURUS, REX, endpoint


def check(server, local):
    with endpoint(server) as lab:
        home = lab.home.resolve()
        source = home / "source dir"
        initial = home / "start dir"
        source.mkdir()
        initial.mkdir()
        startup = home / "startup command"
        startup.write_text(
            '#!/bin/sh\nprintf "%s\\n" "$PWD/$1/$2/$3/$4" >> "$HOME/launch.log"\nexec /bin/cat\n')
        startup.chmod(0o700)
        command = f'''"{startup}" 'two words' "" 'literal $HOME' "界"'''
        lab("new", "source", "-c", str(source), "--shell=none", "--", "/bin/cat")
        mode = "local" if local else "remote"
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_LAUNCH_TEST=mode, SAURUS_TEST_COMMAND=command,
                   SAURUS_TEST_FOLDER=str(initial))
        # On Rex, issue New Tab while the first process query is in flight.
        link = delayed(lab, .120) if server == REX else nullcontext(lab.address)
        with link as address:
            env["SAURUS_TEST_ADDRESS"] = address
            if server == REX:
                env["SAURUS_PENDING_DIRECTORY"] = "1"
            run = subprocess.run(
                ["swift", "test", "--skip-build", "--filter", "desktopTerminalLaunch"], cwd=ROOT,
                env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=50)
        assert run.returncode == 0 and "desktopTerminalLaunch() passed" in run.stdout, run.stdout[-1300:]
        for session, folder, count in [("source", source, 4), ("new", initial, 1), ("fallback", home, 1)]:
            panes = json.loads(lab("block", "ls", "--json", "-s", session))["blocks"]
            assert len(panes) == count, (session, len(panes))
            for b in panes:
                for _ in range(50):
                    p = json.loads(lab("block", "call", "process", "-b", b["block_id"]))
                    fg = p.get("foreground") or p.get("child") or {}
                    if fg.get("cwd") and fg.get("name") != "login":
                        break
                    time.sleep(.05)
                assert fg.get("cwd") and Path(fg["cwd"]).samefile(folder), (session, folder, fg)
        log = home / "launch.log"
        if local:
            assert sorted(log.read_text().splitlines()) == sorted(
                f"{d}/two words//literal $HOME/界" for d in [source, source, source, initial, home])
        else:
            assert not log.exists(), "Local startup command ran on a remote host"
        print(f"{Path(server).name} {mode} passed startup, session, tab, split, floating and missing-directory checks.")


if __name__ == "__main__":
    check(SAURUS, True)
    for executable in (SAURUS, REX):
        check(executable, False)
