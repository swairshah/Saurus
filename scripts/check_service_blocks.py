"""Compare service panes on two disposable servers using only local sockets."""
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile

from check_events import LEAF, Trace, owner
from check_plugins import running
from compare import REX, ROOT, SAURUS, endpoint
from reverse import bridge

SERVICES = {
    "fs.fs": {"download_begin", "upload_begin"},
    "audio.speaker": {"status"},
    "audio.microphone": {"status"},
    "tunnel.listen": {"info"},
    "tunnel.dial": {"info"},
}


def spec(root, kind):
    result = dict(flavor="com.superlogical." + kind)
    if kind.startswith("tunnel."):
        result["options"] = dict(path=str(root / (kind + ".sock")))
    if kind == "fs.fs":
        result["options"] = dict(working_dir=str(root))
    return result


def exercise(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, wait):
        t = Trace(lab, send, wait, ("/bin/cat",))
        t.events()
        principal = t.connect()
        with t.viewer() as viewer:
            second = t.connect(viewer)
            for kind, methods in SERVICES.items():
                block = spec(lab.home, kind)
                result = t.call("new_split", anchor_id=t.bid, direction="vertical", side="after",
                                layout=dict(block=block), focus=True)
                bid, = result["block_ids"]
                attrs = dict(block_id=bid, creator_name=block["flavor"].rsplit(".", 1)[0],
                             flavor=block["flavor"], label=kind.split(".")[1])
                t.expect(("block_created", attrs), owner(bid, "create", owner=principal), t.view())
                description = t.call("describe_block", viewer=viewer, block_id=bid)
                assert description["block"]["placement"] == "placed"
                assert set(description["api"]["methods"]) == methods
                if kind.startswith("tunnel."):
                    info = t.call("block.method", method="info", args={}, block_id=bid)
                    assert info["requested_path"] == block["options"]["path"]
                t.call("own_block", viewer=viewer, mode="request", block_ids=[bid])
                t.expect()
                t.call("own_block", viewer=viewer, mode="take", block_ids=[bid])
                t.expect(owner(bid, "take", owner=second, previous=principal), t.view())
                t.call("disown_block", viewer=viewer, block_ids=[bid])
                t.expect(owner(bid, "disown", owner=principal, previous=second), t.view())
                t.call("detach_block", block_id=bid)
                t.expect(t.view())
                tag = send.start("session.focus_block", session_id=t.sid, block_id=bid)
                error = send.finish(tag, error="not_found")
                assert error["status"] == 404 and bid in error["message"]
                t.call("move_block", block_id=bid, anchor_block_id=t.bid,
                       direction="horizontal", side="before")
                t.expect(t.view())
                t.call("focus_block", block_id=bid)
                t.expect(t.view())
                t.call("block.close", block_id=bid, undoable_for_secs=25)
                t.expect(t.view())
                assert send("client.undo_close")["block_id"] == bid
                t.expect(t.view(), owner(bid, "take", owner=principal), t.view())
                t.call("block.close", block_id=bid)
                t.expect(t.view(), ("block_closed", dict(attrs, reason="request")))
                if kind == "tunnel.listen":
                    assert not (lab.home / (kind + ".sock")).exists()
                assert [b["block_id"] for b in t.call("list_blocks")["blocks"]] == [t.bid]
        print(f"{Path(server).name} passed placement, ownership events, detach, move and undo for five services.")


def block_order(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, wait):
        t = Trace(lab, send, wait, ("/bin/cat",))
        t.events()
        t.connect()
        spare = t.call("new_block", **spec(lab.home, "fs.fs"))["block_id"]
        left, = t.call("new_split", anchor_id=t.bid, direction="horizontal",
                       side="before", layout=LEAF)["block_ids"]
        last, = t.call("new_window", layout=LEAF)["block_ids"]

        def verify():
            assert [r["block_id"] for r in t.call("list_blocks")["blocks"]] == [t.bid, spare, left, last]

        verify()
        t.call("detach_block", block_id=left)
        verify()
        t.call("move_block", block_id=spare, direction="vertical", side="after", anchor_block_id=t.bid)
        verify()
        print(f"{Path(server).name} kept creation order across placement changes.")


def restart(server):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="saurus-services.") as tmp:
        root = Path(tmp)
        command = [SAURUS, "-S", "unix://" + str(root / "control.sock"), "--autostart=false"]
        with running(server, root) as api, bridge(command, api.env, raw=True) as (send, _):
            windows = [dict(layout=dict(block=spec(root, kind))) for kind in SERVICES]
            split = dict(direction="horizontal", before=LEAF, after=dict(block=spec(root, "fs.fs")))
            windows.append(dict(layout=dict(split=split)))
            created = send("session.create", initial_windows=windows)
            sid = created["session_id"]
            parent = created["initial_windows"][-1]
            shell = parent["block_ids"][0]
            send("session.attach", session_id=sid)
            current = send("session.list_blocks", session_id=sid)["blocks"]
            assert all(not row.get("owner") for row in current)
            assert len(send("session.own_block", session_id=sid)["blocks"]) == len(current)
            for kind in ("fs.fs", "audio.speaker", "tunnel.dial"):
                send("session.new_block", session_id=sid, **spec(root, kind))
            before = send("session.list_blocks", session_id=sid)["blocks"]
            keep = {b["block_id"]: b["placement"] for b in before if not b["flavor"].endswith(".fs")}
        with running(server, root) as api, bridge(command, api.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)
            rows = send("session.list_blocks", session_id=sid)["blocks"]
            assert {b["block_id"]: b["placement"] for b in rows} == keep
            assert all(not row.get("owner") for row in rows)
            view = send("session.view", session_id=sid)
            assert len(view["windows"]) == len(windows) - 1
            last = next(win for win in view["windows"] if win["window_id"] == parent["window_id"])
            assert last["layers"][0]["layout"]["block_id"] == last["focused_block_id"] == shell
            listener, = [b for b in rows if b["flavor"].endswith(".listen")]
            info = send("block.method", session_id=sid, block_id=listener["block_id"], method="info", args={})
            assert info["address"] == str(root / "tunnel.listen.sock") and not info.get("last_owner")
            with socket.socket(socket.AF_UNIX) as conn:
                conn.settimeout(2)
                conn.connect(info["address"])
                assert conn.recv(1) == b""
        print(f"{Path(server).name} restored audio, forwarding and the remaining split with the original IDs.")


def desktop(server):
    with endpoint(server) as lab, bridge(
        [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
    ) as (send, _):
        seed = json.loads(lab("new", "services", "--shell=none", "--json", "--", "/bin/cat"))
        sid = seed["session_id"]
        send("session.attach", session_id=sid)
        anchors = list(seed["initial_windows"][0]["block_ids"])
        for i, kind in enumerate(SERVICES):
            anchor = anchors.pop(0)
            created, = send("session.new_split", session_id=sid, anchor_id=anchor,
                            direction="vertical" if i in (1, 2) else "horizontal", side="after",
                            layout=dict(block=spec(lab.home, kind)), focus=True)["block_ids"]
            anchors.extend([anchor, created])
        env = dict(lab.env, SAURUS_SERVICE_LAB=lab.address,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopServicePanes"],
                             env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, timeout=35)
        assert run.returncode == 0 and "desktopServicePanes() passed" in run.stdout, run.stdout[-1800:]
        print(f"Mac on {Path(server).name} switched through five services with one live Ghostty surface.")


if __name__ == "__main__":
    for binary in (REX, SAURUS):
        exercise(binary)
        block_order(binary)
        restart(binary)
        if os.getenv("SAURUS_TEST_DESKTOP_SERVICES") == "1":
            desktop(binary)
