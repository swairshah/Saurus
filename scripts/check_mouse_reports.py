"""Exercise real PTYs, public mouse events, Lua delivery and paged selections."""
import json
from pathlib import Path
import subprocess
import sys
import time

from compare import REX, SAURUS, endpoint
from reverse import bridge


PROGRAM = r"""
import os, tty
tty.setraw(0)
os.write(1, b"\x1b]2;ready\x07")
os.read(0, 1)
os.write(1, b"ABCDEFGH  http://example.org/abc\r\n"
            b"\x1b]8;;https://example.org/hello\x1b\\click here\x1b]8;;\x1b\\\r\n"
            b"XYZ   END\r\n" + "café\r\n".encode() + b"\x1b]2;watching\x07")
os.read(0, 1)
os.write(1, b"\x1b[2J\x1b[H" + (b"a" * 511 + b"\r\n") * 100 + b"\x1b]2;large\x07")
os.read(0, 1)
os.write(1, b"\x1b[?1000h\x1b[?1006h\x1b]2;tracking\x07")
os.read(0, 1)
os.write(1, b"\x1b[?1000l\x1b[?1006l\x1b[2J\x1b[H")
for i in range(145):
    label = b"Row %03d" % i
    if i == 23:
        label = b"\x1b]8;;https://example.org/history\x1b\\" + label + b"\x1b]8;;\x1b\\"
    os.write(1, label + b"\r\n")
os.write(1, b"\x1b]2;history\x07")
while os.read(0, 1024):
    pass
"""

WATCH = r"""
local scope={block_id=rex.block_id}
local term="com.superlogical.terminal"
local function wait(name)
  local ev, ctx=rex.wait(name, scope, 4)
  assert(ev and ctx.block_id==rex.block_id and ev.session_id==rex.session_id, name)
  assert(ev.type=="block_event" and ev.creator_name==term and ev.source=="session")
  return ev
end
rex.block.call(term,"write",{data="!"})
local e=wait("terminal.selection_copied")
assert(e.name=="selection_copied" and e.text=="ABCDE" and e.payload.bytes==5 and not e.id)
e=wait(term..".url_clicked")
assert(e.name=="url_clicked" and e.payload.url=="https://example.org/hello")
return 1
"""


def check(server, client):
    with endpoint(server) as lab:
        created = json.loads(lab("new", "mouse", "--json", "--shell=none", "--",
                                 sys.executable, "-c", PROGRAM))
        sid = created["session_id"]
        bid = created["initial_windows"][0]["block_ids"][0]
        pane = dict(session_id=sid, block_id=bid)
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, until):
            send("session.attach", session_id=sid)
            send("session.own_block", session_id=sid, mode="request", block_ids=[bid])

            def method(name, **args):
                return send("block.method", **pane, method=name, args=args)

            def wait_title(expected):
                for _ in range(200):
                    if method("title").get("title") == expected:
                        return
                    time.sleep(.01)
                raise AssertionError(expected)

            def wheel(dy):
                event = dict(type="wheel", payload=dict(x=1, y=1, delta_y=dy))
                send("block.event", **pane, event=event)

            def drag(start, end, button="left", mods="", scroll=0):
                for action, (x, y) in (("press", start), ("motion", end), ("release", end)):
                    if action == "motion" and scroll:
                        wheel(scroll)
                    payload = dict(button=button, action=action, x=x, y=y, mods=mods)
                    send("block.event", **pane, event=dict(type="mouse", payload=payload))
                barrier = send.start("session.list")
                found = []
                while True:
                    msg = until(lambda _: True)
                    if msg.get("id") == barrier:
                        return found
                    outer = msg.get("payload", {}).get("payload", {})
                    event = outer.get("event", {}).get("payload", {})
                    if event.get("name") in ("url_clicked", "selection_copied"):
                        assert outer["session_id"] == sid and event["block_id"] == bid
                        found.append((event["name"], event["payload"]))

            def selection(text):
                return [("selection_copied", {"text": text, "bytes": len(text.encode())})]

            wait_title("ready")
            method("resize", columns=512, rows=120, cell_width_px=10, cell_height_px=20)
            with subprocess.Popen(
                [client, "-S", lab.address, "--autostart=false", "do", "-s", sid, "-b", bid, "-e", WATCH],
                env=lab.env, cwd=lab.home, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            ) as lua:
                wait_title("watching")
                assert drag((0, 0), (4, 0)) == selection("ABCDE")
                assert drag((2, 1), (2, 1)) == [("url_clicked", {"url": "https://example.org/hello"})]
                out, err = lua.communicate(timeout=7)
                assert not lua.returncode and out.strip() == "1", (out, err[:500])
            assert drag((4, 0), (0, 0)) == selection("ABCD")
            assert drag((15, 0), (15, 0)) == []
            assert drag((0, 1), (5, 1)) == selection("click")
            assert drag((6, 1), (2, 2)) == selection("here\nXYZ")
            assert drag((1, 2), (5, 2), "right") == []
            assert drag((0, 3), (3, 3)) == selection("café")
            assert drag((4, 3), (7, 3)) == []
            assert drag((1, 2), (1, 2)) == []
            assert drag((1, 2), (1, 2)) == selection("XYZ")
            assert drag((1, 2), (1, 2)) == selection("XYZ   END")

            method("write", data="!")
            wait_title("large")
            # Each of these 100 hard lines has 511 visible bytes plus LF.
            large = ("a"*511 + "\n")*100
            result = drag((1, 0), (14, 99))
            name, payload = result[0]
            text = large[1:99*512+15]
            assert name == "selection_copied" and payload == {"bytes":len(text), "id":payload["id"]}
            offset = 0
            while offset < len(text):
                part = method("blob_read", id=payload["id"], offset=offset, max_bytes=8000)
                assert part["total"] == len(text) and part["data"] and text.startswith(part["data"], offset)
                offset += len(part["data"])
                assert part.get("eof", False) == (offset == len(text))

            method("write", data="!")
            wait_title("tracking")
            # Rex retains selection handling after this program changes modes.
            assert drag((0, 0), (4, 0)) == selection("aaaaa")
            assert drag((2, 0), (4, 0), mods="shift") == selection("aaa")
            method("write", data="!")
            wait_title("history")
            assert drag((0, 0), (6, 0)) == selection("Row 026")
            wheel(-9.9)
            assert drag((1, 0), (6, 0)) == selection("ow 026")
            wheel(-50)
            assert drag((0, 0), (6, 0)) == selection("Row 023")
            assert drag((2, 0), (2, 0)) == [("url_clicked", {"url": "https://example.org/history"})]
            assert drag((0, 0), (6, 0), scroll=40) == selection("Row 023\nRow 024\nRow 025")
            method("write", data="!")
            send("block.event", **pane, event=dict(type="paste", payload=dict(text="a")))
            assert drag((1, 0), (6, 0)) == selection("ow 025")
            send("client.key", **pane, key=dict(key="key_z", action="press", text="z"))
            assert drag((0, 0), (6, 0)) == selection("Row 026")
            print(f"{Path(client).name} on {Path(server).name} passed selection, OSC 8, Lua, blob, tracking and scrollback checks.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        for client in (REX, SAURUS):
            check(server, client)
