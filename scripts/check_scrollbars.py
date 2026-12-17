"""Run the native macOS scroll controls against both private servers."""
import os
from pathlib import Path
import subprocess

from check_remote_latency import delayed, first_wheel
from compare import ROOT, REX, SAURUS, endpoint


def check(server):
    with endpoint(server) as lab, delayed(lab, 0.080) as address:
        keys = lab.home / "input"
        lab("new", "scroll", "--shell=none", "--", "/bin/sh", "-c",
            r"""printf 'READY'; read -r reply
            stty -echo -icanon min 1 time 0
            i=1
            while [ "$i" -le 200 ]; do
                printf 'history row %03d\n' "$i"
                i=$((i+1))
            done
            printf 'LIVE PROMPT'
            exec /bin/cat > "$1" """, "scroll", str(keys))
        env = dict(lab.env, SAURUS_SCROLLER_LAB=address,
                   SAURUS_SCROLLER_INPUT=str(keys),
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        if folder := os.getenv("SAURUS_SCROLL_PROOF"):
            env["SAURUS_SCROLL_PROOF"] = folder
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopScrollbar"],
                                cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=45)
        assert result.returncode == 0 and "desktopScrollbar() passed" in result.stdout, result.stdout[-2400:]
        assert keys.read_bytes() == b"xyszr", keys.read_bytes()
        print(f"{Path(server).name} passed overlay, gutter, drag, keyboard, resize, copy and silent input checks.")


if __name__ == "__main__":
    for executable in (SAURUS, REX):
        check(executable)
        first_wheel(executable)
