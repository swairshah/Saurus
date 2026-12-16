"""Compare a real Vim PTY with the terminal bytes a new viewer receives."""

from base64 import b64decode
import json
from pathlib import Path
import sys
import time

from compare import REX, SAURUS, endpoint
from reverse import bridge

# Feed the viewer's exact bytes to a second Ghostty terminal. The title
# marks the point at which it has consumed each frame, without adding
# visible output, moving the cursor or writing to the editor's PTY.
REPLAY = r"""
import os, sys, tty
tty.setraw(0)
for i in range(4):
    os.write(1, f"\033]2;stage-{i}\007".encode())
    while os.read(0, 1) != b"!":
        pass
    with open(sys.argv[1],"rb") as file:
        data = file.read()
    while data:
        data = data[os.write(1, data):]
"""

# Split the echo messages in Vim expressions so the barrier never
# matches the typed command before Vim has finished the operation.
ATTACHED = ":echo 'READY' . '_VIEW'\r"
CHANGED = "G0iINSERTED\x1b:echo 'CHANGED' . '_VIEW'\r"


def compare(server):
    with endpoint(server) as lab:
        doc = lab.home / "demo.txt"
        original = "".join(
            f"line {i:03} café 界 -- sample text\n" for i in range(1, 151)
        )
        doc.write_text(original)
        wire = lab.home / "session.vt"

        def create(name, *argv):
            result = json.loads(lab("new", name, "--json", "--shell=none", "--", *argv))
            return dict(
                session_id=result["session_id"],
                block_id=result["initial_windows"][0]["block_ids"][0],
            )

        editor = create(
            "vim",
            "/bin/sh",
            "-c",
            r"""
            printf 'shell> '
            export HOME="$1" TERM=xterm-256color LANG=en_US.UTF-8
            /usr/bin/vim -N -u NONE -i NONE -n --noplugin --cmd 'set t_RV= t_u7= noswapfile' -- "$1/demo.txt"
            printf 'RETURNED'; read ignored
        """,
            "editor",
            str(lab.home),
        )
        copy = create("view", sys.executable, "-c", REPLAY, str(wire))
        command = [SAURUS, "-S", lab.address, "--autostart=false"]
        with (
            bridge(command, lab.env, raw=True) as (api, _),
            bridge(command, lab.env) as (client, read),
        ):
            for pane in [editor, copy]:
                api("session.attach", session_id=pane["session_id"])

            def call(pane, method, **args):
                return api("block.method", **pane, method=method, args=args)

            def screen(pane):
                return call(
                    pane, "format", format="vt", extra_cursor=True, extra_style=True
                )["content"]

            def wait(check):
                for _ in range(300):
                    if check():
                        return
                    time.sleep(0.02)
                raise AssertionError((screen(editor)[-182:], call(copy, "title")))

            wait(
                lambda: "line 002" in screen(editor)
                and call(copy, "title").get("title") == "stage-0"
            )
            call(editor, "write", data=ATTACHED)
            wait(lambda: "READY_VIEW" in screen(editor))
            client("saurus.subscribe", label="new-viewer")
            bid = editor["block_id"]
            client(
                "saurus.watch",
                blocks=[bid],
                sizes={bid: dict(cols=80, rows=24, cell_width_px=8, cell_height_px=16)},
            )

            def chunk(kind):
                return b64decode(
                    read(lambda m: m["type"] == kind and m["block_id"] == bid)["data"]
                )

            stages = [
                ("", b"READY_VIEW", "line 002"),
                (CHANGED, b"CHANGED_VIEW", "INSERTEDline 150"),
                (":q!\r", b"RETURNED", "shell> RETURNED"),
            ]
            for i, (keys, mark, expected) in enumerate(stages, 1):
                if keys:
                    call(editor, "write", data=keys)
                    data = b""
                else:
                    data = chunk("replay")
                while mark not in data:
                    data += chunk("output")
                wire.write_bytes(data)
                call(copy, "write", data="!")
                wait(lambda: call(copy, "title").get("title") == f"stage-{i}")
                plain = call(editor, "format", trim=True)["content"]
                assert expected in plain, (server, i, plain[-320:])
                src, dst = screen(editor), screen(copy)
                if src != dst:
                    j = next(
                        (k for k, (x, y) in enumerate(zip(src, dst)) if x != y),
                        min(len(src), len(dst)),
                    )
                    raise AssertionError(
                        (
                            server,
                            i,
                            j,
                            src[max(0, j - 18) : j + 78],
                            dst[max(0, j - 18) : j + 78],
                        )
                    )
                assert call(editor, "modes") == call(copy, "modes"), (server, i)
            assert doc.read_text() == original
            print(
                f"{Path(server).name} matched Vim text, cursor, styles and modes at attachment, after editing and on return to the shell."
            )


if __name__ == "__main__":
    for app in (REX, SAURUS):
        compare(app)
