"""Run actual macOS shortcut handlers and shell processes on private servers."""
from contextlib import nullcontext
import json
from pathlib import Path
import shlex
import subprocess
import time

from compare import REX, ROOT, SAURUS, endpoint
from check_remote_latency import delayed
from reverse import bridge


def check():
    with endpoint(SAURUS) as lab:
        path = (lab.home / "tab's working directory").resolve()
        path.mkdir()
        lab("new","one", "--shell=none", "--", "/bin/zsh","-f")
        first = json.loads(lab("block","ls","--json"))["blocks"][0]["block_id"]
        lab("send","-b",first,"--submit","cd -- "+shlex.quote(str(path)))
        def child():
            return json.loads(lab("block","call","process","-b",first))["child"]
        for _ in range(60):
            if child()["cwd"] == str(path):
                break
            time.sleep(.025)
        else:
            raise AssertionError("shell did not change directory")
        lab("new","two","--shell=none","--","/bin/cat")
        env = dict(lab.env, SAURUS_TAB_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_TEST_FOLDER=str(path))
        result = subprocess.run(
            ["swift","test","--skip-build","--filter","desktopTabShortcuts"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        print(result.stdout)
        assert not result.returncode and "desktopTabShortcuts() passed" in result.stdout


def pipelined(server):
    with endpoint(server) as lab:
        lab("new","order","--shell=none","--","/bin/cat")
        sid = json.loads(lab("ls","--json"))["sessions"][0]["session_id"]
        block = json.loads(lab("block","ls","--json"))["blocks"][0]
        bid, wid = block["block_id"], block["window_id"]
        def pid():
            return json.loads(lab("block","call","process","-b",bid))["child"]["pid"]
        before = pid()
        with bridge([SAURUS,"-S",lab.address,"--autostart=false"],lab.env,raw=True) as (api,_):
            api("session.attach",session_id=sid)
            for index in range(100):
                method, target = ("block.close",dict(block_id=bid)) if index%2 else (
                    "session.close_window", dict(window_id=wid))
                closed = api.start(method,session_id=sid,undoable_for_secs=10,**target)
                undo = api.start("client.undo_close")
                api.finish(closed)
                assert api.finish(undo)["block_id"] == bid
        assert pid() == before
        print(f"{Path(server).name}: 100 pipelined close and undo pairs kept the original shell process.")


def whole_session_range(server, rtt=0):
    with endpoint(server) as lab, (delayed(lab, rtt) if rtt else nullcontext(lab.address)) as address:
        for label in ("work", "range"):
            lab("new", label, "--shell=none", "--", "/bin/cat")
        for label in ("B", "C"):
            lab("window", "new", label, "-s", "range", "--shell=none", "--", "/bin/cat")

        def terminals():
            result = []
            for label in ("work", "range"):
                view = json.loads(lab("session", "inspect", label, "--json"))
                for window in view["windows"]:
                    bid = window["focused_block_id"]
                    proc = json.loads(lab("block", "call", "process", "-b", bid))["child"]
                    result.append((view["session_id"], window["window_id"], bid, proc["pid"]))
            return result

        original = terminals()
        env = dict(lab.env, SAURUS_RANGE_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_RANGE_ADDRESS=address)
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopWholeSessionRange"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=55)
        assert not result.returncode and "desktopWholeSessionRange() passed" in result.stdout, result.stdout[-1400:]
        assert len(original) == 4 and terminals() == original
        print(f"{Path(server).name} (+{rtt * 1000:g} ms) restored both selections with their original order and PIDs.")


if __name__ == "__main__":
    check()
    for server in (SAURUS, REX):
        pipelined(server)
        whole_session_range(server)
    whole_session_range(REX, .120)
