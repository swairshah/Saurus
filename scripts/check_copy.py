"""Exercise Find and copy mode on delayed, private servers."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import threading
import time

from check_remote_latency import delayed
from check_session_traffic import Meter
from compare import ROOT, REX, SAURUS, endpoint
from reverse import bridge


def input_during_copy():
    # An arrow or first key after Escape must reach the PTY even before
    # either of two in-flight style requests has received a reply.
    replies = threading.Event()
    replies.set()
    with endpoint(REX) as lab, delayed(lab, .04, reply_gate=replies) as address:
        marker = lab.home / "typed"
        lab("new", "keys", "--shell=none", "--", "/bin/sh", "-c",
            r"""printf '\033cfirst\r\nsecond\r\n'; read -r key; printf %s "$key" >"$1"; exec /bin/cat""",
            "fixture", str(marker))
        bid = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        with bridge([SAURUS, "-S", address, "--autostart=false"], lab.env) as (send, until):
            send("saurus.subscribe", label="Copy mode input")
            send("saurus.watch", blocks=[bid])
            until(lambda m: m.get("type") == "replay" and m.get("block_id") == bid)
            replies.clear()
            try:
                captures = []
                for row in (0, 1):
                    area = {"from": {"tag": "active", "x": 0, "y": row},
                            "to": {"tag": "active", "x": 14, "y": row}}
                    captures.append(send.start("block.method", block_id=bid, method="format",
                        args={"format": "vt", "area": area, "trim": True, "max_bytes": 524288}))
                key = send.start("block.method", block_id=bid, method="write", args={"data": "go\r"})
                deadline = time.monotonic() + 2
                while not marker.exists() or marker.read_text() != "go":
                    assert time.monotonic() < deadline, "typing blocked on a copy-mode response"
                    time.sleep(.01)
            finally:
                replies.set()
            assert send.finish(key)["bytes_written"] == 3
            for token, expected in zip(reversed(captures), ("second", "first")):
                assert expected in send.finish(token)["content"]
            print("Rex received input before either copy-mode response was released.", flush=True)


def check(exe, *, dense=False):
    meter = Meter()
    with endpoint(exe) as lab, delayed(lab, 0.120, meter=meter) as address:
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
            read -r more
            read -r enter
            printf '\033[?1049h\033[2J\033[HFULL SCREEN\033[3;1H'
            printf 'é👩🏽‍💻🇯🇵界\033[4;1H⏰︎कि\033[32mZ\033[0m'
            read -r leave
            printf '\033[?1049l\r\nBACK TO SHELL'
            read -r large
            exec "$1" -I -u -c '
import sys
sys.stdout.write("\033c")
wide = "界界界界界"
if sys.argv[1] == "dense":
    wide = "".join("\033[38;2;132;178;%dm界" % n for n in range(140,145))
for i in range(16000):
    sys.stdout.write("\033[3%dmstyled-%05d %s\033[0m\n" % (i%3+1,i,wide))
sys.stdout.write("\033[3;35m" + "W"*242 + "界 wrap\033[0m\n\n")
sys.stdout.write("\033[38;2;12;34;56mLARGE END\033[0m")
sys.stdout.flush()
sys.stdin.readline()
' "$2"
""", "fixture", sys.executable, "dense" if dense else "plain")
        frame = lab.home / "copy.png"
        env = dict(lab.env, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_COPY_FRAME=str(frame),
                   SAURUS_COPY_ADDRESS=address, SAURUS_COPY_DENSE="1" if dense else "0")
        result = subprocess.run(
            ["swift", "test", "--disable-xctest", "--skip-build", "--filter", "desktopCopyViewport"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=60)
        revision = json.loads(lab("api", "call", "server.version", "{}"))["api_revision"]
        print(Path(exe).name, "API", revision, "dense" if dense else "normal", result.stdout, flush=True)
        control = meter.bytes - meter.data()[1]
        print(control, "bytes of control traffic including setup", flush=True)
        assert not result.returncode and "desktopCopyViewport() passed" in result.stdout
        if revision == 31:
            # Re-reading history from scratch at each jump would exceed
            # this even if all selected rows ultimately looked correct.
            assert control < (3072 if dense else 1280) * 1024, control
        return frame.read_bytes()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rex-server", default=REX)
    args = parser.parse_args()
    input_during_copy()
    previous = None
    for dense in (False, True):
        local = check(SAURUS, dense=dense)
        remote = check(args.rex_server, dense=dense)
        assert local == remote, "The rendered Copy Mode frames differ between servers."
        assert local != previous, "Changing the colors had no effect on the rendered frame."
        previous = local
        print("Matching Copy Mode frames for", "dense" if dense else "normal", "history.")
