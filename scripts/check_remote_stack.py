"""Run the installed Files and Monitor Lua modules across two disposable servers."""
import argparse
import json
from pathlib import Path
import shlex
import shutil
import subprocess

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def check(plugin, source, destination):
    binary = plugin / "bin/rexstack.saurus-original"
    if not binary.exists():
        binary = plugin / "bin/rexstack"
    assert binary.is_file()
    with endpoint(source) as local, endpoint(destination) as remote, delayed(remote, .085) as address:
        local("new", "Local", "--shell=none", "--", "/bin/cat")
        project = (remote.home / "Remote project's files").resolve()
        project.mkdir()
        (project / "remote-marker.md").touch()
        session = json.loads(remote("new", "Project", "--json", "--cwd", str(project),
                                    "--shell=none", "--", "/bin/cat"))
        block = session["initial_windows"][0]["block_ids"][0]
        remote("split", "-b", block, "--split", "below", "--shell=none", "--", "/bin/cat")
        layer = json.loads(remote("session", "inspect", "Project", "--json"))["windows"][0]["layers"][0]
        initial = layer["layout"]
        assert initial["split"]["direction"] == "vertical"

        # Share the helper path just as on two Macs with identical installs.
        # Bind every subprocess to its private socket, including the pause
        # command issued by the plugin on the configuration server.
        for target in (local, remote):
            folder = target.home / "bin"
            folder.mkdir()
            cli = folder / "rex"
            cli.write_text("#!/bin/sh\nexec " + shlex.join(
                [SAURUS, "-S", target.address, "--autostart=false"]) + ' "$@"\n')
            cli.chmod(0o700)
        helper = local.home / "bin/rexstack"
        helper.write_text(f"""#!/bin/sh
set -eu
case "$1" in
  pause) export REX_BIN_DIR={shlex.quote(str(local.home / 'bin'))} ;;
  tree|monitor)
    export REX_BIN_DIR={shlex.quote(str(remote.home / 'bin'))}
    printf '%s\\n' "$@" >> {shlex.quote(str(remote.home / 'commands'))} ;;
  *) exit 1 ;;
esac
export CFFIXED_USER_HOME="$HOME"
exec {shlex.quote(str(binary))} "$@"
""")
        helper.chmod(0o700)
        shutil.copytree(plugin / "rex/lua/rexstack", local.home / "rexstack")
        (local.home / "init.lua").write_text(f"""
local plugin = {{dir={json.dumps(str(local.home))},options={{leader="cmd+p"}}}}
require("rexstack.files")(plugin)
require("rexstack.monitor")(plugin)
""")
        local("config", "reload")
        env = dict(local.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_STACK_LOCAL=local.address, SAURUS_STACK_REMOTE=address,
                   SAURUS_STACK_BLOCK=block)
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopRemoteStack"],
                                env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=45)
        assert result.returncode == 0 and "desktopRemoteStack() passed" in result.stdout, result.stdout[-2200:]
        assert (remote.home / "commands").read_text().splitlines() == [
            "tree", "--dir", str(project), "monitor", "--pane", block]
        current = json.loads(remote("session", "inspect", "Project", "--json"))["windows"][0]["layers"][0]
        assert current["layout"] == initial
        print(f"{Path(source).name} → {Path(destination).name} toggled Files and Monitor around two panes at 85 ms RTT.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plugin", type=Path, help="trusted, built rex-stack plugin directory")
    options = parser.parse_args()
    for left in (SAURUS, REX):
        for right in (REX, SAURUS):
            check(options.plugin.resolve(), left, right)
