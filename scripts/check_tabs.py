"""Run actual macOS shortcut handlers and shell processes on a private server."""
import json
from pathlib import Path
import shlex
import subprocess
import time

from compare import ROOT, SAURUS, endpoint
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


def pipelined():
    with endpoint(SAURUS) as lab:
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
        print("100 pipelined close and undo pairs kept the original shell process.")


if __name__ == "__main__":
    pipelined()
    check()
