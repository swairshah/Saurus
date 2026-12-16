"""Exercise the Mac Activity list and history with two live panes on each server."""
import json
import os
import subprocess
from pathlib import Path

from compare import REX, ROOT, SAURUS, endpoint


def check(server):
    with endpoint(server) as lab:
        def program(status):
            return ("--shell=none", "--", "/bin/sh", "-c",
                    r"printf '\033]7501;" + status + r"\007'; read -r done")

        lab("new", "activity", *program("state=working:progress=36:app=codex"))
        first = json.loads(lab("block", "ls", "--json"))["blocks"][0]["block_id"]
        lab("split", "-b", first, "--split", "right",
            *program("state=blocked:app=claude:msg=QXBwcm92ZQ"))
        lab("focus", first)
        env = dict(lab.env, SAURUS_ACTIVITY_LAB="1",
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_ACTIVITY_ADDRESS=lab.address)
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopActivityHistory"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, timeout=55)
        assert result.returncode == 0 and "desktopActivityHistory() passed" in result.stdout, (
            result.stdout[-2400:])
        tab = json.loads(lab("session", "inspect", "activity", "--json"))["windows"][0]
        assert tab["focused_block_id"] == first and not tab.get("zoomed_block_id"), tab
        assert len(json.loads(lab("block", "ls", "--json"))["blocks"]) == 2
        print(f"{Path(server).name} restored both reporting panes, their focus and zoom.")


def completions(server):
    with endpoint(server) as lab:
        lab("new", "main", "--shell=none", "--", "/bin/cat")
        lab("new", "job", "--shell=none", "--", "/bin/sh", "-c", "read -r command")
        lab("new", "agent", "--shell=none", "--", "/bin/sh", "-c",
            r"printf '\033]7501;state=working:app=codex\007'; read -r command; "
            r"printf '\033]7501;state=done:app=codex\007'; "
            r"while read -r command; do case $command in "
            r"exit) break ;; repeat) printf '\033]7501;state=done:app=codex:msg=dXBkYXRlZA:progress=99\007' ;; "
            r"start) printf '\033]7501;state=working:app=codex\007' ;; "
            r"cancel) printf '\033]7501;state=clear\007\033]2;cancel\007' ;; "
            r"clear-*) printf '\033]7501;state=working:app=codex\007\033]7501;state=%s:app=codex\007"
            r"""\033]7501;state=clear\007\033]2;%s\007' "${command#clear-}" "$command" ;; """
            r"*) printf '\033]7501;state=working:app=codex\007\033]7501;state=%s:app=codex\007' "
            r'''"$command" ;; esac; done''')
        env = dict(lab.env, SAURUS_COMPLETION_LAB=lab.address,
                   SAURUS_AUDIBLE_COMPLETION=os.environ.get("SAURUS_AUDIBLE_COMPLETION", ""),
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopCompletionEvents"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, timeout=45)
        assert result.returncode == 0 and "desktopCompletionEvents() passed" in result.stdout, (
            result.stdout[-2000:])
        print(f"{Path(server).name} chimed once per job and clean exit, including immediate status clears. Cancellation stayed silent.")


def mute_windows(server):
    with endpoint(server) as lab:
        lab("new", "mute", "--shell=none", "--", "/bin/sh", "-c",
            r"while true; do printf '\033]7501;state=working:app=pi\007'; read -r step || exit; "
            r"printf '\033]7501;state=done:app=pi\007'; read -r step || exit; done")
        env = dict(lab.env, SAURUS_MUTE_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopMuteWindows"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, timeout=45)
        assert result.returncode == 0 and "desktopMuteWindows() passed" in result.stdout, result.stdout[-2000:]
        print(f"{Path(server).name} kept mute across three windows and played one tone after unmuting.")


def terminal_notifications(server):
    with endpoint(server) as lab:
        lab("new", "main", "--shell=none", "--", "/bin/cat")
        lab("new", "notices", "--shell=none", "--", "/bin/sh", "-c",
            r"while read -r label; do "
            r"""printf '\033]9;%s\007\033]777;notify;Build;Finished;ok\007\033]9;4;1;42\007' "$label"; """
            "done")
        env = dict(lab.env, SAURUS_NOTICE_LAB=lab.address,
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopTerminalNotifications"],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, timeout=45)
        assert result.returncode == 0 and "desktopTerminalNotifications() passed" in result.stdout, (
            result.stdout[-2200:])
        print(f"{Path(server).name} delivered background OSC 9 and 777 notices and reopened the reporting pane.")


if __name__ == "__main__":
    for executable in (SAURUS, REX):
        check(executable)
        completions(executable)
        mute_windows(executable)
        terminal_notifications(executable)

