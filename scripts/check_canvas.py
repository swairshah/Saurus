#!/usr/bin/env python3
"""An overview refresh must leave an existing terminal's owner and dimensions alone."""
from compare import endpoint, REX, ROOT, SAURUS
from check_remote_latency import delayed
from check_rex_desktop import wait_for
from check_session_traffic import Meter
from reverse import bridge
import argparse
import json
import os
import subprocess
import sys
import time


def check(exe):
    with endpoint(exe) as server:
        cmd = [SAURUS, "-S", server.address, "--autostart=false"]
        created = subprocess.run([*cmd, "new", "canvas", "--shell=none", "--json", "--",
                                  "/bin/sh", "-c", r"printf '\033[31mRED\033[0m\nnext\n'; cat"],
                                 env=server.env, cwd=server.home, check=True, capture_output=True, timeout=8)
        block = json.loads(created.stdout)["block_id"]
        with bridge(cmd, server.env) as (send, until):
            send("saurus.subscribe", label="Overview")
            until(lambda m: m.get("type") == "state")
            def invoke(method, **args):
                return send("block.method", block_id=block, method=method, args=args)
            first = invoke("size")
            assert (first["columns"], first["rows"]) == (80, 24), first
            assert (first["cell_width_px"], first["cell_height_px"]) == (8, 16), first
            assert not first.get("owner") and not first["desired"], first
            send("saurus.watch", blocks=[block])
            until(lambda m: m.get("type") == "replay" and m.get("block_id") == block)
            invoke("resize", cols=112, rows=39, cell_width_px=9, cell_height_px=18)
            before = invoke("size")
            assert before["owner"] == before["desired"][0]["client_id"]
            assert (before["cell_width_px"],before["cell_height_px"]) == (9,18)
            with bridge(cmd, server.env) as (preview, wait):
                preview("saurus.subscribe", label="Preview")
                wait(lambda m: m.get("type") == "state")
                for _ in range(25):
                    info = preview("block.method", block_id=block, method="size", args={})
                    assert info == before, info
                    area = {"from":{"tag":"active","x":0,"y":0},
                            "to":{"tag":"active","x":info["columns"]-1,"y":info["rows"]-1}}
                    data = preview("block.method", block_id=block, method="format",
                                   args={"area":area,"format":"vt","trim":True,"max_bytes":524288})
                    if "next" in data["content"]:
                        break
                    time.sleep(.05)
                assert "\x1b[" in data["content"] and "RED" in data["content"] and "next" in data["content"]
            assert invoke("size") == before
            print(f"{exe.split('/')[-1]} provided a color preview without changing ownership or dimensions.")


def native(exe, *, dense=False):
    """Run CanvasSampler on unowned terminals, including a paged legacy capture."""
    meter = Meter()
    with endpoint(exe) as lab, delayed(lab, 0, meter=meter) as address:
        script = r"""
import sys
sys.stdout.write(("界" * 34 + "\n") * int(sys.argv[1]))
sys.stdout.write("\x1b[31m" + "".join("line%03d\n" % i for i in range(61)))
if sys.argv[2] == "dense":
    # Exercise the full-page fallback. Even after dropping history the
    # active rows exceed the sampler's initial 64 KiB suffix.
    for y in range(19):
        for x in range(79):
            sys.stdout.write("\x1b[38;2;%d;150;177;48;2;%d;214;232;4;1mX" % (170+x, 200-x))
        sys.stdout.write("\n")
    sys.stdout.write("\x1b[0m")
else:
    sys.stdout.write("".join("line%03d\n" % i for i in range(61,80)))
sys.stdout.write("last界\n\n\n\x1b[0m\x1b]2;done\x07")
sys.stdout.flush()
sys.stdin.readline()
"""
        blocks = []
        cases = (("medium", 310), ("dense", 0)) if dense else (("short", 0), ("paged", 16000))
        for name, lines in cases:
            session = json.loads(lab("new", name, "--shell=none", "--json", "--",
                                     sys.executable, "-I", "-u", "-c", script, str(lines), name))
            bid = session["initial_windows"][0]["block_ids"][0]
            wait_for("terminal fixture", lambda: "done" in lab("block", "call", "title", "-b", bid))
            blocks.append(bid)

        def sizes():
            return [json.loads(lab("block", "call", "size", "-b", bid)) for bid in blocks]

        before = sizes()
        assert all(not row["owner"] and not row["desired"] for row in before)
        env = dict(lab.env, SAURUS_CANVAS_ADDRESS=address, SAURUS_TEST_HELPER=os.path.abspath(SAURUS))
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "canvasRemoteViewport"],
                             cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, timeout=45)
        if run.returncode or "canvasRemoteViewport() passed" not in run.stdout:
            raise AssertionError(run.stdout[-2000:])
        assert sizes() == before
        revision = json.loads(lab("api", "call", "server.version", "{}"))["api_revision"]
        # Include setup traffic but rule out downloading the entire scrollback.
        # Dense screens need a second, larger suffix when the first starts
        # inside the live rows. Their bound covers both replies.
        assert meter.bytes < (512 if dense else 256) * 1024, meter.bytes
        print(exe.split("/")[-1], "API", revision, "showed the live rows, colors and blank lines on both terminals.",
              meter.bytes, "bytes including connection setup.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true")
    parser.add_argument("--rex-server", default=REX)
    args = parser.parse_args()
    for app in (SAURUS, args.rex_server):
        check(app)
        if args.native:
            native(app)
            native(app, dense=True)
