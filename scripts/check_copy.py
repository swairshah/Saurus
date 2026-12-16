"""Exercise the Mac client's local copy buffer with two delayed private servers."""

from pathlib import Path
import subprocess

from check_remote_latency import delayed
from compare import ROOT, REX, SAURUS, endpoint


def check(exe):
    with endpoint(exe) as lab, delayed(lab, 0.120) as address:
        # Write only after attach, so this exercises live output instead of a
        # server's replay limit. Keep the last prompt on the active line.
        lab("new", "copy", "--shell=none", "--", "/bin/sh", "-c",
            r"""printf 'READY'; read -r reply
            i=1
            while [ "$i" -le 120 ]; do
                printf '\033[1;31mline %03d\033[0m  /workspace/milestones/task-%03d\n' "$i" "$i"
                i=$((i+1))
            done
            printf '\033[38;2;12;34;56mworkspace\033[0m > completed'
            exec /bin/cat""")
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_COPY_ADDRESS=address)
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopCopyViewport"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=60)
        print(Path(exe).name, result.stdout, flush=True)
        assert not result.returncode and "desktopCopyViewport() passed" in result.stdout


if __name__ == "__main__":
    check(SAURUS)
    check(REX)
