#!/usr/bin/env python3
"""An overview refresh must leave an existing terminal's owner and dimensions alone."""
from compare import endpoint, REX, SAURUS
from reverse import bridge
import json
import subprocess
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


if __name__ == "__main__":
    for app in (SAURUS, REX):
        check(app)
