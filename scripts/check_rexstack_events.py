"""Test a trusted rex-stack installation with two temporary Git repositories.

The only injected delay is in a temporary launcher for the first checkpoint.
The checkpoint listener and the binary it runs come from the supplied install.
"""
import argparse
import base64
import json
import os
from pathlib import Path
import select
import shlex
import subprocess
import time

from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server, cli, plugin):
    installed = plugin / "bin/rexstack"
    # Local installs with the legacy CLI shim retain the compiled binary here.
    binary = installed.with_name("rexstack.saurus-original")
    if not binary.exists():
        binary = installed
    script = plugin / "checkpoints/rex/checkpoints.lua"
    assert binary.is_file() and script.is_file()
    with endpoint(server) as lab:
        gate = lab.home / "release"
        marker = lab.home / "started"
        launch = lab.home / "bin/rexstack"
        launch.parent.mkdir()
        launch.write_text(f"""#!/bin/sh
set -eu
touch {shlex.quote(str(marker))}
ticks=0
while [ ! -e {shlex.quote(str(gate))} ]; do
    ticks=$((ticks + 1))
    [ "$ticks" -lt 500 ] || exit 1
    sleep .02
done
exec {shlex.quote(str(binary))} "$@"
""")
        launch.chmod(0o700)
        env = dict(lab.env, REXD_PLUGIN_DIR=str(lab.home))
        env.pop("GIT_DIR", None)
        env.pop("GIT_WORK_TREE", None)
        env.pop("GIT_INDEX_FILE", None)

        def git(path, *args):
            return subprocess.check_output(["git", "-C", path, *args],
                                           text=True, env=env, timeout=5).strip()

        def repo(label):
            path = lab.home / label
            path.mkdir()
            git(path, "init", "-q")
            (path / "file").write_text("original contents")
            git(path, "add", "file")
            git(path, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                "commit", "-qm", "initial")
            (path / "file").write_text(label)
            return path, git(path, "rev-parse", "HEAD")

        def turn(path):
            message = base64.urlsafe_b64encode(path.name.encode()).decode().rstrip("=")
            source = (r"printf '\033]7501;state=working:app=codex:msg=" + message +
                      r"\007\033]7501;state=done\007'; read -r x")
            return json.loads(lab("new", path.name, "-c", str(path), "--json",
                                  "--shell=none", "--", "/bin/sh", "-c", source))

        first, second = repo("first"), repo("second")
        proc = subprocess.Popen([cli, "-S", lab.address, "--autostart=false", "do", str(script),
                                 "--all", "--fail-fast", "--for=20s"], cwd=lab.home, env=env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

        def wait(description, predicate):
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    raise AssertionError(proc.communicate())
                value = predicate()
                if value:
                    return value
                time.sleep(.025)
            raise TimeoutError(description)

        try:
            assert select.select([proc.stderr], [], [], 5)[0]
            ready = proc.stderr.readline()
            assert "listening:" in ready, ready
            info = turn(first[0])
            wait("first turn did not launch checkpoint", marker.is_file)
            # While Git is busy, unrelated title changes must not displace
            # the next agent's working and done events from the Lua queue.
            with bridge([SAURUS, "-S", lab.address, "--autostart=false"], env, raw=True) as (send, _):
                sid = info["session_id"]
                send("session.attach", session_id=sid)
                for i in range(240):
                    send("session.set_window_label", session_id=sid,
                         window_id=info["initial_windows"][0]["window_id"], label=str(i))
            turn(second[0])
            lab("config", "reload")
            gate.touch()
            for path, before in (first, second):
                ref = wait(f"missing checkpoint in {path.name}", lambda: git(
                    path, "for-each-ref", "--format=%(refname)", "refs/rexstack/checkpoints/"))
                assert git(path, "show", f"{ref}:file") == path.name
                assert git(path, "log", "-1", "--format=%s", ref) == path.name
                assert git(path, "rev-parse", ref + "^") == before
                assert git(path, "rev-parse", "HEAD") == before and not git(path, "diff", "--cached")
            print(f"{Path(cli).name} on {Path(server).name} saved both agent checkpoints across a burst and reload.")
        finally:
            gate.touch()
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plugin", type=Path, help="trusted, built rex-stack plugin directory")
    args = parser.parse_args()
    for server in (REX, SAURUS):
        for cli in (REX, SAURUS):
            check(server, cli, args.plugin.resolve())
