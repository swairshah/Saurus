"""Run the installed Files, Monitor and Checkpoints modules across disposable servers."""
import argparse
from contextlib import nullcontext
import json
from pathlib import Path
import shlex
import shutil
import subprocess

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def check(plugin, source, destination, *, per_host=False, native=False):
    binary = plugin / "bin/rexstack.saurus-original"
    if not binary.exists():
        binary = plugin / "bin/rexstack"
    assert binary.is_file()
    with endpoint(source) as local, endpoint(destination) as remote, delayed(remote, .085) as address:
        (local.home / "local-marker.md").touch()
        local("new", "Local", "--cwd", str(local.home.resolve()), "--shell=none", "--", "/bin/cat")
        project = (remote.home / "Remote project's files").resolve()
        project.mkdir()
        (project / "remote-marker.md").touch()
        if per_host:
            # Only the remote machine has this repository and its checkpoint.
            git_env = dict(remote.env, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null")
            for key in ("GIT_DIR", "GIT_INDEX_FILE", "GIT_WORK_TREE"):
                git_env.pop(key, None)

            def run(*args):
                return subprocess.check_output(args, cwd=project, env=git_env, text=True, timeout=10).strip()

            run("git", "init", "-q")
            run("git", "config", "user.name", "Stack Test")
            run("git", "config", "user.email", "stack@example.com")
            note = project / "remote-marker.md"
            note.write_text("initial version\n")
            run("git", "add", note.name)
            run("git", "commit", "-qm", "initial")
            head = run("git", "rev-parse", "HEAD")
            note.write_text("saved version\n")
            checkpoint = run(binary, "checkpoint", "save", "--dir", project, "--agent", "lab",
                             "--note", "Remote change")
            assert len(checkpoint) >= 7
            note.write_text("latest version\n")
        session = json.loads(remote("new", "Project", "--json", "--cwd", str(project),
                                    "--shell=none", "--", "/bin/cat"))
        block = session["initial_windows"][0]["block_ids"][0]
        remote("split", "-b", block, "--split", "below", "--shell=none", "--", "/bin/cat")
        layer = json.loads(remote("session", "inspect", "Project", "--json"))["windows"][0]["layers"][0]
        initial = layer["layout"]
        assert initial["split"]["direction"] == "vertical"

        # Bind every subprocess to its private socket. In the shared-path
        # case the plugin executes pause locally and the TUI remotely.
        for target in (local, remote):
            folder = target.home / "bin"
            folder.mkdir()
            cli = folder / "rex"
            cli.write_text("#!/bin/sh\nexec " + shlex.join(
                [SAURUS, "-S", target.address, "--autostart=false"]) + ' "$@"\n')
            cli.chmod(0o700)

        def configure(target, pane_host):
            helper = target.home / "bin/rexstack"
            helper.write_text(f"""#!/bin/sh
set -eu
case "$1" in
  pause) export REX_BIN_DIR={shlex.quote(str(target.home / 'bin'))} ;;
  checkpoint) case "$2" in list|show) ;; *) exit 1 ;; esac ;;
  tree|monitor)
    export REX_BIN_DIR={shlex.quote(str(pane_host.home / 'bin'))}
    printf '%s\\n' "$@" >> {shlex.quote(str(pane_host.home / 'commands'))} ;;
  *) exit 1 ;;
esac
export CFFIXED_USER_HOME="$HOME"
exec {shlex.quote(str(binary))} "$@"
""")
            helper.chmod(0o700)
            shutil.copytree(plugin / "rex/lua/rexstack", target.home / "rexstack")
            config = f"""
local plugin = {{dir={json.dumps(str(target.home))},options={{leader="cmd+p"}}}}
require("rexstack.files")(plugin)
require("rexstack.monitor")(plugin)
"""
            if target is remote or native:
                config += 'require("rexstack.checkpoints")(plugin)\n'
            if per_host and not native and target is local:
                (local.home / "plugins").mkdir()
                shutil.copy(ROOT / "examples/plugins/remote_stack.lua", local.home / "plugins")
                config += 'require("plugins.remote_stack")\n'
            (target.home / "init.lua").write_text(config)
            target("config", "reload")

        configure(local, local if per_host else remote)
        if per_host:
            configure(remote, remote)
        env = dict(local.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_STACK_LOCAL=local.address, SAURUS_STACK_REMOTE=address,
                   SAURUS_STACK_BLOCK=block, SAURUS_STACK_HOST_ACTIONS=str(int(per_host)))
        if native:
            env["SAURUS_STACK_NATIVE"] = "1"
        if per_host:
            env["SAURUS_STACK_CHECKPOINT"] = checkpoint
        with (endpoint(destination) if per_host and not native else nullcontext()) as empty:
            if empty:
                empty("new", "Unconfigured", "--shell=none", "--", "/bin/cat")
                env["SAURUS_STACK_EMPTY"] = empty.address
            result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopRemoteStack"],
                                    env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=45)
            if empty:
                blocks = json.loads(empty("block", "ls", "-s", "Unconfigured", "--json"))["blocks"]
                assert len(blocks) == 1
        assert result.returncode == 0 and "desktopRemoteStack() passed" in result.stdout, result.stdout[-2200:]
        assert (remote.home / "commands").read_text().splitlines() == [
            "tree", "--dir", str(project), "monitor", "--pane", block]
        if per_host:
            assert note.read_text() == "latest version\n"
            assert run("git", "rev-parse", "HEAD") == head
            assert (local.home / "commands").read_text().splitlines() == [
                "tree", "--dir", str(local.home.resolve())]
        current = json.loads(remote("session", "inspect", "Project", "--json"))["windows"][0]["layers"][0]
        assert current["layout"] == initial
        mode = "separate installs" if per_host else "shared path"
        if native:
            mode = "per-host shortcut settings"
        actions = "Files, Monitor and Checkpoints" if per_host else "Files and Monitor"
        print(f"{Path(source).name} → {Path(destination).name} ran {actions} at 85 ms RTT ({mode}).", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plugin", type=Path, help="trusted, built rex-stack plugin directory")
    parser.add_argument("--host-shortcuts", action="store_true", help="use Mac settings for matching Lua actions")
    options = parser.parse_args()
    for left in (SAURUS, REX):
        for right in (REX, SAURUS):
            if not options.host_shortcuts:
                check(options.plugin.resolve(), left, right)
            check(options.plugin.resolve(), left, right, per_host=True, native=options.host_shortcuts)
