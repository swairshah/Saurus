#!/usr/bin/env python3
"""Run the same public CLI requests against two isolated local servers."""

from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import subprocess
import time

ROOT = Path(__file__).resolve().parent.parent
REX = os.environ.get("REX_CLI", "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")
SAURUS = os.environ.get("SAURUS_CLI", str(ROOT / "dist/saurus"))


@contextmanager
def endpoint(exe):
    with TemporaryDirectory(prefix="saurus-compare.", dir="/tmp") as tmp:
        home = Path(tmp)
        sock = home / "server.sock"
        address = "unix://" + str(sock)
        config = home / "init.lua"
        config.touch()
        (home / ".zprofile").write_text("export SAURUS_LAB_LOGIN=yes\n")
        # A shell can outlive the server long enough to recreate .zsh_history
        # while TemporaryDirectory is removing this disposable home.
        (home / ".zshrc").write_text("unset HISTFILE\nSAVEHIST=0\nexport SAURUS_LAB_INTERACTIVE=yes\n")
        env = {k: v for k, v in os.environ.items() if not k.startswith(("REX_", "SAURUS_", "XDG_"))}
        env.update(HOME=tmp, SHELL='/bin/zsh', ZDOTDIR=tmp, XDG_CONFIG_HOME=tmp, XDG_STATE_HOME=tmp, XDG_DATA_HOME=tmp,
                   SAURUS_HOME=tmp, SAURUS_CONFIG=str(config), SAURUS_SOCKET=str(sock), REX_CONFIG=str(config))
        command = [exe, "server", "run", "--listen", address, "--state-dir", str(home / "state"),
                   "--restore=false", "--config", str(config)]
        log = home / "server.log"
        with log.open("wb") as stream:
            proc = subprocess.Popen(command, env=env, cwd=tmp, stdout=stream, stderr=stream)
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError(log.read_text(errors="replace")[-4096:])
                if sock.is_socket():
                    break
                time.sleep(0.05)
            else:
                raise TimeoutError("test socket did not appear")

            def request(*argv):
                result = subprocess.run([REX, "-S", address, "--autostart=false", "--timeout=3s", *argv],
                                        cwd=tmp, env=env, capture_output=True, timeout=6)
                if result.returncode:
                    raise ValueError(result.stderr.decode().strip()[:350])
                return result.stdout.decode()

            request.address = address
            request.env = env
            request.home = home
            yield request
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def scenario(exe):
    results = {}
    with endpoint(exe) as call:
        def get(*args):
            flags = list(args)
            flags.insert(flags.index("--") if "--" in flags else len(flags), "--json")
            return json.loads(call(*flags))

        def view():
            return get("session", "inspect", sid)

        def layout():
            return view()["windows"][0]["layers"][0]["layout"]

        def block_ids():
            return [b["block_id"] for b in get("block", "ls", "-s", sid)["blocks"]]

        def check(name, task):
            try:
                value = task()
                results[name] = value
            except (ValueError, KeyError, IndexError, TypeError, subprocess.TimeoutExpired) as error:
                results[name] = {"error": str(error)}

        call("new", "lab", "--json", "--shell=none", "--", "/bin/cat")
        sessions = get("ls")["sessions"]
        sid = sessions[0]["session_id"]
        results["session list"] = [s["label"] for s in sessions]
        first = block_ids()[0]
        results["leaf"] = layout().get("rect")
        check("client identity", lambda: get("client", "ls")["clients"][0]["info"]["kind"])
        call("split", "-b", first, "--split", "below", "--ratio", "30", "--shell=none", "--", "/bin/cat")
        second = next(k for k in block_ids() if k != first)
        check("vertical direction", lambda: layout()["split"]["direction"])
        check("split ratio", lambda: round(layout()["split"]["ratio"], 3))
        check("focus after split", lambda: view()["windows"][0]["focused_block_id"] == second)
        check("pane order", lambda: layout()["split"]["before"]["block_id"] == first)
        check("placement", lambda: sorted(b["placement"] for b in get("block", "ls", "-s", sid)["blocks"]))
        check("layer ID", lambda: all(b.get("layer_id") for b in get("block", "ls", "-s", sid)["blocks"]))
        check("pane layer type", lambda: view()["windows"][0]["layers"][0]["kind"])
        call("send", "-b", second, "rex-界")
        call("send-key", "-b", second, "Enter")
        time.sleep(0.12)
        check("capture text", lambda: call("capture", "-b", second, "--trim").strip())
        check("isolated input", lambda: call("capture", "-b", first, "--trim").strip())
        check("capture HTML", lambda: "rex-" in call("capture", "-b", second, "--format", "html"))
        check("swap", lambda: (call("swap", first, second), layout()["split"]["before"]["block_id"] == second)[1])
        check("move", lambda: (call("move", first, "left", second), layout()["split"]["direction"])[1])
        check("focus", lambda: (call("focus", first), view()["windows"][0]["focused_block_id"] == first)[1])
        check("zoom", lambda: (call("zoom", first, "--on"), view()["windows"][0].get("zoomed_block_id") == first)[1])
        check("clear zoom", lambda: (call("zoom", first, "--off"), not view()["windows"][0].get("zoomed_block_id"))[1])
        check("session label", lambda: view()["label"])
        check("Lua session view", lambda: call("do", "-s", sid, "-e", "print(rex.session.view({}).label)").strip())
        check("new tab", lambda: (call("window", "new", "other", "-s", sid, "--shell=none", "--", "/bin/cat"),
                                  len(view()["windows"]))[1])
        def startup(*flags):
            result = get("run", "-s", sid, *flags, "--env", "CHECK_VALUE=test", "--keep-open", "--",
                         "/bin/sh", "-c", 'printf "[%s|%s|%s|%s]" "$SAURUS_LAB_LOGIN" "$SAURUS_LAB_INTERACTIVE" "$CHECK_VALUE" "$1"',
                         "sh", "one two;end")
            block = result["block_ids"][0]
            for _ in range(50):
                captured = call("capture", "-b", block, "--trim").strip()
                if "one two;end]" in captured:
                    return captured
                time.sleep(0.02)
            raise ValueError(f"missing command output {captured!r}")

        check("login shell", lambda: startup("--shell=/bin/zsh"))
        check("interactive shell", lambda: startup("--shell=/bin/zsh", "--interactive"))
        check("direct command", lambda: startup("--shell=none"))
        check("API revision", lambda: json.loads(call("api", "call", "server.version"))["api_revision"])
    return results


if __name__ == "__main__":
    original, ours = scenario(REX), scenario(SAURUS)
    mismatch = 0
    for name, ref in original.items():
        value = ours.get(name)
        if value != ref or isinstance(ref, dict) and "error" in ref:
            print(f"Difference in {name}    Rex {ref!r}    Saurus {value!r}")
            mismatch += 1
        else:
            print(f"OK  {name}")
    print(f"{len(original) - mismatch} of {len(original)} scenario checks matched.")
    raise SystemExit(1 if mismatch else 0)
