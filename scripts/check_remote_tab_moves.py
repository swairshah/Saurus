"""Exercise a selected range through the real Mac workspace on a private, delayed connection."""
import argparse
import json
from pathlib import Path
import subprocess

from check_remote_latency import delayed
from compare import REX, ROOT, SAURUS, endpoint


def check(server, helper, size=7, rtt=.120):
    with endpoint(server) as lab, delayed(lab, rtt) as address:
        for label, count in (("source", size + 2), ("target", 2)):
            lab("new", label, "--shell=none", "--", "/bin/cat")
            for index in range(1, count):
                lab("window", "new", f"{label}{index}", "-s", label, "--shell=none", "--", "/bin/cat")

        def snapshot():
            tabs = []
            for label in ("source", "target"):
                view = json.loads(lab("session", "inspect", label, "--json"))
                for w in view["windows"]:
                    bid = w["focused_block_id"]
                    pid = json.loads(lab("block", "call", "process", "-b", bid))["child"]["pid"]
                    tabs.append((view["session_id"], w["window_id"], bid, pid))
            return tabs

        original = snapshot()
        assert len(original) == size + 4
        env = dict(lab.env, SAURUS_REORDER_ADDRESS=address, SAURUS_RANGE_MOVE_LAB="1",
                   SAURUS_RANGE_COUNT=str(size), SAURUS_TEST_HELPER=str(Path(helper).resolve()))
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopRangeMoves"],
                             env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             timeout=60)
        print(Path(server).name, Path(helper).name, f"{size} tabs (+{rtt * 1000:g} ms)")
        for line in run.stdout.splitlines():
            if line.startswith("Tab group "):
                print(line)
        assert snapshot() == original, "changed terminal process, tab order or session ID"
        assert run.returncode == 0 and "desktopRangeMoves() passed" in run.stdout, run.stdout[-1600:]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="also measure a previous helper on Rex Server")
    parser.add_argument("--large", action="store_true", help="move 35 tabs across the 32-request boundary")
    args = parser.parse_args()
    size = 35 if args.large else 7
    if args.baseline:
        check(REX, args.baseline, size)
    for server in (REX, SAURUS):
        check(server, SAURUS, size)
