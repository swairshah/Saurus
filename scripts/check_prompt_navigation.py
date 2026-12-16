"""Jump through marked shell history before and after attaching the Mac terminal."""
from pathlib import Path
import subprocess
import time

from compare import ROOT, REX, SAURUS, endpoint

COMMAND = r"""
for phase in saved live; do
    i=1
    while [ "$i" -le 12 ]; do
        printf '\033]133;A\007\033[32m%s-prompt-%02d\033[0m > \033]133;B\007command\033]133;C\007\n' "$phase" "$i"
        j=1
        while [ "$j" -le 11 ]; do
            printf 'row %d of %d\n' "$j" "$i"
            j=$((j+1))
        done
        printf '\033]133;D;0\007'
        i=$((i+1))
    done
    printf 'end-%s' "$phase"
    read -r input
done
"""


def check(server):
    with endpoint(server) as lab:
        lab("new", "prompts", "--shell=none", "--", "/bin/sh", "-c", COMMAND)
        for _ in range(100):
            if "end-saved" in lab("capture", "-s", "prompts", "--trim"):
                break
            time.sleep(0.03)
        else:
            raise AssertionError("Missing history before connecting the client")
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_PROMPTS_ADDRESS=lab.address)
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "jumpAcrossReplayedAndLivePrompts"],
                                env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=40)
        assert not result.returncode and "jumpAcrossReplayedAndLivePrompts() passed" in result.stdout, (
            result.stdout[-1300:])
        print(f"{Path(server).name} passed ⌘↑, ⌘↑, ⌘↓ in restored scrollback and live output.")


if __name__ == "__main__":
    for server in (SAURUS, REX):
        check(server)
