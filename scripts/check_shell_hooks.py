"""Check the packaged helper and a Homebrew-style symlink using private zsh profiles."""
import json
from pathlib import Path
import shlex
import tempfile
import time
from urllib.parse import unquote, urlsplit

from compare import SAURUS, endpoint


def eventually(read, matches, name):
    deadline = time.monotonic() + 5
    while True:
        result = read()
        if matches(result):
            return result
        if time.monotonic() >= deadline:
            raise AssertionError((name, result))
        time.sleep(0.04)


def check(binary):
    with endpoint(str(binary)) as lab:
        for rc in (".zshenv", ".zprofile", ".zshrc", ".zlogin"):
            with (lab.home / rc).open("a") as f:
                f.write(f'print -r -- {rc} >> "$ZDOTDIR/startup"\n')
        directory = lab.home / "project's files $42"
        directory.mkdir()
        lab("new", "hooks", "--cwd=" + str(lab.home))
        pane = json.loads(lab("block", "ls", "-s", "hooks", "--json"))["blocks"][0]["block_id"]

        def call(method):
            return json.loads(lab("block", "call", method, "-b", pane))

        def send(line):
            lab("send", "-b", pane, "--submit", line)

        def cwd():
            url = call("pwd").get("pwd", "")
            return Path(unquote(urlsplit(url).path)).resolve() if url else None

        eventually(cwd, lambda p: p == lab.home.resolve(), "initial OSC 7")
        assert (lab.home / "startup").read_text().splitlines() == [".zshenv", ".zprofile", ".zshrc", ".zlogin"]
        send("cd -- " + shlex.quote(str(directory)))
        eventually(cwd, lambda p: p == directory.resolve(), "directory with spaces")
        eventually(lambda: call("title")["title"], lambda title: title.endswith(directory.name), "prompt title")
        # Send from a shell builtin so process exit tracking cannot clear
        # the status for us. The next OSC 133 prompt must retire it.
        send(r"builtin printf '\033]7501;state=working:app=codex\007'; read -r input")
        def records():
            return call("program_status")["records"]

        eventually(records, lambda rows: any(row["state"] == "working" for row in rows), "working")
        send("finish")
        eventually(records, lambda rows: not rows, "status after prompt")
        print(f"{binary.name} loaded the login files once, reported the directory and title, and cleared active work.")


if __name__ == "__main__":
    helper = Path(SAURUS).resolve()
    check(helper)
    with tempfile.TemporaryDirectory(prefix="saurus-links.", dir="/tmp") as tmp:
        link = Path(tmp) / "bin/saurus"
        link.parent.mkdir()
        link.symlink_to(helper)
        check(link)
