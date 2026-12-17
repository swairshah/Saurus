#!/usr/bin/env python3
"""Exercise the packaged Saurus client on a real, disposable Rex server."""

from base64 import b64decode, b64encode
from contextlib import contextmanager
import json
import queue
import subprocess
import sys
import threading
import time

from compare import REX, ROOT, SAURUS, endpoint


@contextmanager
def bridge(cmd, env, *, raw=False, recovery_token=None, disconnect=False):
    argv = [*cmd, "bridge"]
    if raw:
        argv.append("--raw")
    if recovery_token is not None:
        assert not raw
        argv.append("--desktop-recovery")
    proc = subprocess.Popen(argv, env=env, stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    inbox = queue.Queue()
    history = []
    serial = 0

    def read():
        try:
            for line in proc.stdout:
                inbox.put(json.loads(line))
        finally:
            inbox.put(None)

    threading.Thread(target=read, daemon=True).start()

    def until(predicate):
        deadline = time.monotonic() + 8
        while True:
            for i, msg in enumerate(history):
                if predicate(msg):
                    return history.pop(i)
            try:
                msg = inbox.get(timeout=max(0, deadline - time.monotonic()))
            except queue.Empty:
                raise TimeoutError(f"bridge timeout with {len(history)} unrelated messages")
            if msg is None:
                raise ValueError(proc.stderr.read(2048).decode())
            if msg.get("error") and not predicate(msg):
                raise ValueError(msg["error"]["message"])
            history.append(msg)

    def start(api, **payload):
        nonlocal serial
        serial += 1
        msg = dict(type="request", id=str(serial), method=api, payload=payload)
        proc.stdin.write(json.dumps(msg).encode() + b"\n")
        proc.stdin.flush()
        return str(serial)

    def finish(key, error=None):
        msg = until(lambda m: m.get("type") == "response" and m.get("id") == key)
        if error:
            assert msg.get("error", {}).get("code") == error, msg
            return msg["error"]
        if msg.get("error"):
            raise ValueError(msg["error"]["message"])
        return msg.get("payload", {})

    def send(api, **payload):
        return finish(start(api, **payload))

    send.start = start
    send.finish = finish

    try:
        if recovery_token is not None:
            proc.stdin.write(recovery_token.encode() + b"\n")
            proc.stdin.flush()
        yield send, until
        if disconnect:
            assert recovery_token is not None
            proc.stdin.write(b'{"type":"saurus.disconnect"}\n')
            proc.stdin.flush()
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise
    if disconnect:
        assert proc.returncode == 0, proc.stderr.read(2048)


def check(rex):
    cmd = [SAURUS, "-S", rex.address, "--autostart=false"]
    def run(*args, status=0):
        result = subprocess.run([*cmd, *args], env=rex.env, cwd=rex.home, capture_output=True, timeout=9)
        if result.returncode != status:
            raise ValueError(f"{args[:3]} returned {result.returncode}    {result.stderr.decode()[:400]}")
        return result.stdout.decode()

    def view():
        return json.loads(run("session", "inspect", "interop", "--json"))

    def blocks():
        return json.loads(run("block", "ls", "-s", "interop", "--json"))["blocks"]

    created = json.loads(run("new", "interop", "--shell=none", "--json", "--", "/bin/cat"))
    bid = created["block_id"]
    sid = created["session_id"]
    assert view()["session_id"] == sid and blocks()[0]["block_id"] == bid
    run("send", "-b", bid, "--enter", "replay-界")
    run("send-key", "-b", bid, "Enter")
    assert "replay-界" in run("capture", "-b", bid, "--trim")
    assert "replay-" in rex("capture", "-b", bid, "--trim")
    print("Saurus CLI created a session and exchanged Unicode input with Rex.")

    with bridge(cmd, rex.env) as (send, until):
        def state_matching(predicate):
            def matches(m):
                if m.get("type") != "state":
                    return False
                for session in m["state"]["sessions"]:
                    if session["session_id"] == sid and session.get("windows") and predicate(session["windows"][0]):
                        return True
                return False
            return until(matches)["state"]

        def read(kind, key):
            msg = until(lambda m: m.get("type") == kind and m["block_id"] == key)
            return b64decode(msg["data"])

        send("saurus.subscribe", label="Test")
        state_matching(lambda w: w["focused_block_id"] == bid)
        send("saurus.watch", blocks=[bid])
        assert "replay-界".encode() in read("replay", bid)
        for cols, metrics in [(108, (9, 19)), (109, (0, 19)), (110, (0, 0))]:
            send("block.method", block_id=bid, method="resize",
                 args={"cols": cols, "rows": 32, "cell_width_px": metrics[0], "cell_height_px": metrics[1]})
            size = send("block.method", block_id=bid, method="size", args={})
            assert (size["columns"], size["rows"]) == (cols, 32), size
            assert (size["cell_width_px"], size["cell_height_px"]) == (9, 19), size
        send("block.method", block_id=bid, method="write", args={"base64": b64encode("live-π\r".encode()).decode()})
        text = b""
        while b"live-\xcf\x80" not in text:
            text += read("output", bid)
        assert b"rex1;" not in text
        print("The desktop bridge restored a real Ghostty snapshot and read live PTY output.")
        entry = rex.home / "Saurus path's test"
        entry.write_text("marker")
        directory = send("block.method", block_id=bid, method="list_dir",
                         args={"files": True, "path":str(rex.home), "prefix":"Saurus path"})
        assert directory["status"] == "ok"
        assert any(row["name"] == entry.name and row["file"] for row in directory["entries"])
        print("The remote path browser returned the matching file with spaces and a quote.")

        def dimensions():
            return send("block.method", block_id=bid, method="size", args={})
        owner = dimensions()["owner"]
        assert owner
        with bridge(cmd, rex.env) as (second, await_second):
            second("saurus.subscribe", label="Second")
            second("saurus.watch", blocks=[bid])
            await_second(lambda m: m.get("type") == "replay" and m["block_id"] == bid)
            second("block.method", block_id=bid, method="resize", args={"cols": 93, "rows": 27})
            assert dimensions()["owner"] == owner and dimensions()["columns"] == 110
            send("saurus.watch", blocks=[])
            transferred = dimensions()
            assert transferred["owner"] and transferred["owner"] != owner
            assert transferred["columns"] == 93
            send("saurus.watch", blocks=[bid])
            read("replay", bid)
            second("saurus.watch", blocks=[])
            assert dimensions()["owner"] == owner
            # The returning owner reflows the 93-column snapshot on the
            # resize marker. Check that replay here so the zoom assertion
            # below reads the fresh snapshot from the next attachment.
            assert dimensions()["columns"] == 110
            assert "live-π".encode() in read("replay", bid)
        print("Two desktop clients handed off terminal ownership and applied deferred sizes.")
        spec = {"block": {"options": {"shell": "none", "login": False, "command": ["/bin/cat"]}}}
        split = send("session.new_split", anchor_id=bid, layout=spec, direction="horizontal",
                     side="after", ratio=0.6, focus=True)
        other = split["block_id"]
        state_matching(lambda w: w["focused_block_id"] == other and len(w["layers"][0]["blocks"]) == 2)
        send("saurus.watch", blocks=[bid, other])
        read("replay", other)
        send("session.resize_pane", block_id=bid, split_id=split["split_ids"][0], ratio=0.45)
        state_matching(lambda w: w["layers"][0]["layout"].get("ratio") == 0.45)
        send("session.zoom_block", block_id=other)
        state_matching(lambda w: w.get("zoomed_block_id") == other)
        send("saurus.watch", blocks=[other])
        rex("send", "-b", bid, "hidden-marker")
        rex("send-key", "-b", bid, "Enter")
        send("session.zoom_block", block_id=other)
        send("saurus.watch", blocks=[other, bid])
        assert b"hidden-marker" in read("replay", bid)
        rex("focus", bid)
        state_matching(lambda w: w["focused_block_id"] == bid and w["layers"][0]["layout"].get("ratio") == 0.45)
        send("session.set_block_label", block_id=bid, label="primary")
        state_matching(lambda w: w["layers"][0]["blocks"][0]["label"] == "primary")
        original = view()["windows"][0]["window_id"]
        send("block.method", block_id=other, method="write", args={"data":"moved-marker\\r"})
        moved = send("saurus.move_to_tab", block_id=other)
        assert moved["window_id"] != original and moved["block_id"] == other
        assert len(view()["windows"]) == 2 and len(blocks()) == 2
        assert "moved-marker" in rex("capture","-b",other,"--trim")
        send("saurus.move_to_tab", block_id=other, destination=original)
        assert len(view()["windows"]) == 1 and len(blocks()) == 2
        assert "moved-marker" in rex("capture","-b",other,"--trim")
        print("Moving a running pane to a new tab and back preserved its ID and output.")
        send("block.close", block_id=other, undo=True)
        state_matching(lambda w: len(w["layers"][0]["blocks"]) == 1 and w["layers"][0]["blocks"][0]["label"] == "primary")
        print("Split, resize, zoom, background output, reattach, external focus, rename and close passed.")

    script = r"""
    local current=assert(rex.session.view{})
    assert(current.label=="interop")
    local pane=assert(rex.block())
    assert(pane:write{data="lua-check\r"})
    local job=assert(rex.exec.session({"/bin/echo","detached"},{block=pane.id,timeout=3}))
    assert(job.ok and job.output=="detached")
    rex.on("window_label_changed",function(ctx,event)
      assert(event.label=="via-timer" and ctx.session_id==current.session_id)
      assert(event.window_id==current.active_window_id)
      print("timer-ok")
      rex.stop(0)
    end)
    rex.after(0.01,function()
      assert(rex.session.set_window_label{window_id=current.active_window_id,label="via-timer"})
    end)
    """
    assert "timer-ok" in run("do","-s",sid,"-b",bid,"-e",script,"--for=2s","--fail-fast")
    assert "lua-check" in rex("capture","-b",bid,"--trim")
    assert len(blocks())==1
    print("Lua inspection, input, detached jobs, timers and event delivery passed.")
    run("run", "-s", sid, "--wait", "--shell=none", "--json", "--", "/bin/sh", "-c", "exit 9", status=9)
    job = json.loads(run("run", "-s", sid, "--shell=none", "--keep-open", "--json", "--",
                         "/bin/sh", "-c", "sleep 0.2; exit 7"))
    waited = json.loads(run("wait", job["block_id"], "--for", "3s", "--json", status=7))
    assert waited["exit_code"] == 7
    run("window", "new", "other", "-s", sid, "--shell=none", "--json", "--", "/bin/cat")
    assert any(w["label"] == "other" for w in view()["windows"])
    print("Saurus returned the Rex terminal exit status and created a second tab.")

    (rex.home / "first.txt").write_bytes(b"first")
    (rex.home / "second file").write_bytes(b"\x00second")
    run("insert", "-s", sid, "-b", bid, "--", "first.txt", "second file")
    capture = run("capture", "-b", bid, "--trim").replace("\n", "")
    assert capture.index("first.txt") < capture.index("second")
    assert next((rex.home / "state/uploads").rglob("second file")).read_bytes() == b"\x00second"
    print("Terminal upload placed two files on Rex and inserted both paths in order.")

    sent = rex.home / "sent"
    sent.mkdir()
    (sent / "text").write_bytes(b"file contents\0")
    (sent / "link").symlink_to("text")
    run("cp", "-s", sid, "-r", "sent", ":" + str(rex.home / "copied"))
    run("cp", "-s", sid, "-r", ":" + str(rex.home / "copied"), "received")
    received = rex.home / "received"
    assert (received / "link").is_symlink() and (received / "link").read_bytes() == b"file contents\0"
    print("Recursive upload and download passed with the reference server.")
    subprocess.run([sys.executable, str(ROOT / "scripts/check_forwards.py"), SAURUS],
                   env=rex.env, check=True, timeout=24)


def check_reflow(lab):
    cmd = [SAURUS, "-S", lab.address, "--autostart=false"]
    lab("new", "reflow", "--json", "--shell=none", "--", "/bin/sh", "-c",
                         r"""read -r line; printf '\033c'; for i in 1 2 3 4 5 6 7; do printf '%100s\n' x; done; printf 'prompt$ '; exec /bin/cat""")
    bid = json.loads(lab("block", "ls", "-s", "reflow", "--json"))["blocks"][0]["block_id"]
    with bridge(cmd, lab.env) as (owner, read), bridge(cmd, lab.env) as (guest, receive):
        owner("saurus.subscribe", label="Owner")
        owner("block.method", block_id=bid, method="resize", args={"cols": 80, "rows": 24})
        owner("saurus.watch", blocks=[bid])
        read(lambda m: m["type"] == "replay")
        owner("block.method", block_id=bid, method="write", args={"data": "go\r"})
        echo = b""
        while b"prompt$ " not in echo:
            echo += b64decode(read(lambda m: m["type"] == "output")["data"])
        guest("saurus.subscribe", label="Viewer")
        guest("block.method", block_id=bid, method="resize", args={"cols": 110, "rows": 38})
        guest("saurus.watch", blocks=[bid])
        data = b64decode(receive(lambda m: m["type"] == "replay")["data"])
        assert b"prompt$ " in data and b"\x1b[8;9H" in data, data[-95:]
        assert owner("block.method", block_id=bid, method="size", args={})["columns"] == 80
    print("The viewer reflowed seven wrapped lines and placed the cursor immediately after the prompt.")


if __name__ == "__main__":
    with endpoint(REX) as rex:
        check(rex)
        check_reflow(rex)
    with endpoint(SAURUS) as local:
        check_reflow(local)
