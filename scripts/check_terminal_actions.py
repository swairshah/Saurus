"""Compare live terminal edits, subsequent cursor placement and scrollback."""

from base64 import b64decode
import json
import os
from pathlib import Path
import sys

from check_routes import cli, run
from compare import REX, SAURUS, endpoint
from reverse import bridge

# Hold the PTY between stages. The final write delimits even a no-op clear
# without a timeout and shows exactly where typing resumes after the edit.
PROGRAM = """
import os, tty
tty.setraw(0)
os.write(1, b'READY')
os.read(0, 1)
os.write(1, %r)
os.read(0, 1)
os.write(1, b'@end')
os.read(0, 1)
"""
LINE = "\r\nold\r\n\x1b[31mmid界xy\x1b[2D".encode()
STATUS = b"\x1b]7501;state=working:app=codex\x07\x1b[?2004h"
CASES = [
    ("edit", LINE, "mid界xy", "mid界@end"),
    ("below", LINE + b"\x1b[5;2Hbelow\x1b[3;6H", "mid界xy\n\n below", "mid界@end\n\n below"),
    ("first", b"\x1bcfirst row", "first row", "first row@end"),
    ("history", b"\n" * 90 + LINE, "mid界xy", "mid界@end"),
    ("alternate", b"\x1b[?1049h" + LINE, "old\nmid界xy", "old\nmid界@end"),
    ("reset", STATUS + LINE, "", "@end"),
    ("reset-alt", b"\x1b[?1049h" + STATUS + LINE, "", "@end"),
]


def check(lab, label, initial, expected, typed):
    created = json.loads(run(lab, "new", label, "--shell=none", "--json", "--",
                             sys.executable, "-c", PROGRAM % initial))
    bid, sid = created["block_id"], created["session_id"]
    reset = label.startswith("reset")
    action = "com.superlogical.terminal." + ("reset" if reset else "clear")
    with bridge(cli(lab), lab.env) as (send, wait):
        def method(name, **params):
            return send("block.method", block_id=bid, method=name, args=params)

        def until(marker):
            data = bytearray()
            while marker not in data:
                msg = wait(lambda m: m["type"] in ("replay", "output") and m["block_id"] == bid)
                data.extend(b64decode(msg["data"]))
            return bytes(data)

        def capture():
            return run(lab, "capture", "-b", bid, "--trim").decode().strip()

        send("saurus.subscribe", label="Terminal actions")
        send("saurus.watch", blocks=[bid])
        until(b"READY")
        method("write", data="1")
        until(initial[-5:])
        if reset:
            assert method("program_status")["records"]
        result = send("client.action", action=action, session_id=sid, block_id=bid)
        assert result["result"] == {}
        if reset:
            assert not method("program_status")["records"]
        got = capture()
        assert got == expected, (label, got, expected)
        method("write", data="2")
        output = until(b"@end")
        got = capture()
        assert got == typed, (label, got, typed)
        if label == "alternate":
            assert output == b"@end"
        if reset:
            assert output == b"\x18\x1bc@end"
        return output


def compare(exe):
    with endpoint(exe) as lab:
        outputs = {case[0]: check(lab, *case) for case in CASES}
        print(f"{Path(exe).name} passed {len(outputs)} clear and reset cases.")
        return outputs


if __name__ == "__main__":
    local = compare(SAURUS)
    if os.access(REX, os.X_OK):
        reference = compare(REX)
        assert local == reference, (local, reference)
        print("Both servers emitted identical terminal edits for the attached client.")
