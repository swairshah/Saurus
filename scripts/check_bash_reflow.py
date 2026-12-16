#!/usr/bin/env python3
"""Compare a real Bash PTY, server grid and Mac viewer through a font change."""

from base64 import b64decode
import json
from pathlib import Path
import re

from check_remote_latency import REX, SAURUS, desktop

rc = r"""unset HISTFILE
export LC_ALL=C
cd "$HOME/play" || exit 9
printf '\033c'
for i in 1 2 3 4 5; do printf '%100s\n' x; done
printf '\033[1;32muser@server\033[0m:\033[1;34m~/play\033[0m$ cd\n'
printf '\033[1;32muser@server\033[0m:\033[1;34m~\033[0m$ cd play/\n'
PS1='\[\033[1;32m\]user@server\[\033[0m\]:\[\033[1;34m\]\w$ \[\033[0m\]'
turn=0
next_prompt() {
    if [ "$turn" = 1 ]; then
        PS1='\[\033[32m\]next\[\033[0m\]$ '
    fi
    turn=$((turn+1))
}
PROMPT_COMMAND=next_prompt
"""

class Bash:
    @staticmethod
    def start(lab):
        (lab.home / "play").mkdir()
        profile = lab.home / "interactive.bash"
        profile.write_text(rc)
        lab("new", "reflow", "--shell=none", "--", "/bin/sh", "-c",
            'read -r line; export BASH_SILENCE_DEPRECATION_WARNING=1 HOME="$1"; '
            'exec /bin/bash --noprofile --rcfile "$2" -i', "bash-fixture", str(lab.home), str(profile))

    @staticmethod
    def check(lab, until, stdout):
        rows = json.loads(next(line.removeprefix("Bash rows ") for line in stdout.splitlines()
                               if line.startswith("Bash rows ")))
        raw = b""
        for _ in range(64):
            raw += b64decode(until(lambda m: m["type"] == "output")["data"])
            text = re.sub(rb"\x1b\[[0-9;]*[mK]", b"", raw)
            if b"next$ ls" in text:
                break
        # macOS /bin/bash occasionally prints a real job-control diagnostic
        # while launching ls. Preserve it, and reject ANY invented blank row.
        expected = ["user@server:~/play$ ls", "next$ ls"]
        lines = text.split(b"\r\n")
        if len(lines) == 3 and re.fullmatch(
                rb"bash: child setpgid \(([0-9]+) to \1\): Operation not permitted", lines[1]):
            expected.insert(1, lines[1].decode())
            print("Bash printed a job-control diagnostic in the PTY.")
        remote = lab("capture", "-s", "reflow", "--trim").splitlines()
        trace = dict(pty=raw, server=remote[-4:], mac=rows)
        assert lines == [b"ls", *[s.encode() for s in expected[1:]]], trace
        assert remote[-len(expected):] == rows == expected, trace


if __name__ == "__main__":
    for millis in (20, 40, 80, 150):
        for server in (REX, SAURUS):
            print(f"Interactive Bash, 80x24 owner, {millis} ms simulated RTT on {Path(server).name}")
            desktop(server, millis / 1000, bash=Bash)
