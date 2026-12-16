"""Check foreground program changes with live PTYs and the actual desktop bridge."""
import os
import shutil
import subprocess
import sys
from pathlib import Path

from compare import ROOT, SAURUS, REX, endpoint


def check(server, label, legacy=False):
    with endpoint(server) as lab:
        lab("new", "icons", "--shell=none", "--", "/bin/zsh", "-f")
        # Named test programs stay in the foreground until the test sends Return.
        binary = lab.home / "pi"
        subprocess.run(["/usr/bin/cc", "-x", "c", "-", "-o", binary], check=True,
                       input=br'''#include <unistd.h>
#include <stdio.h>
#include <string.h>
int main(int n, char **argv) {
    if (strstr(argv[0], "/codex")) {
        printf("\033]7501;state=working:app=codex\007");
        fflush(stdout);
    }
    if (strstr(argv[0], "/nvim")) {
        printf("\033]2;Editing notes\007\033]7501;state=working:app=codex:title=TmVzdGVk\007");
        fflush(stdout);
    }
    char c;
    return read(0, &c, 1) != 1;
}
''')
        for name in ("codex", "2.1.347", "agy", "nvim"):
            shutil.copy(binary, lab.home / name)
        (lab.home / "claude").symlink_to(lab.home / "2.1.347")
        # Match Pi's launcher, which execs a Node script under node_modules/.bin.
        if shutil.which("node"):
            script = lab.home / "node_modules/@earendil-works/pi-coding-agent/dist/cli.js"
            script.parent.mkdir(parents=True)
            script.write_text("#!/usr/bin/env node\nprocess.stdin.once('data',()=>process.exit(0))\n")
            script.chmod(0o755)
            binary.unlink()
            binary.symlink_to(script)
        (lab.home / "workbench.py").write_text("input()\n")
        env = dict(lab.env, SAURUS_PROGRAM_LAB=str(lab.home), SAURUS_PYTHON=sys.executable,
                   SAURUS_LEGACY_LAB="1" if legacy else "0",
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopProgramTransitions"],
                                env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=65)
        if result.returncode or "desktopProgramTransitions() passed" not in result.stdout:
            raise AssertionError(label + "\n" + result.stdout[-1600:])
        print(f"{label} switched through Pi, Codex, Claude Code, Antigravity, Neovim with a nested status and a Python script, "
              "returning to the shell tile each time.", flush=True)
        if not legacy:
            print(f"{label} chimed once per agent return and stayed quiet for the editor and script.")


if __name__ == "__main__":
    check(SAURUS, "Saurus")
    check(REX, "Rex")
    if legacy := os.environ.get("SAURUS_PREVIOUS_CLI"):
        check(legacy, "Older Saurus", legacy=True)
