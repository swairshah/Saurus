#!/usr/bin/env python3
"""Optional concurrent close and recovery check on disposable PTYs."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import threading
import time
from compare import endpoint, REX, SAURUS
from reverse import bridge


def check(exe, clients=6, rounds=20):
    with endpoint(exe) as server:
        cmd = [SAURUS, "-S", server.address, "--autostart=false"]
        for index in range(clients):
            server("new", f"group-{index}", "--shell=none", "--", "/bin/cat")
        sessions = json.loads(server("ls","--json"))["sessions"]
        assert len(sessions)==clients
        gate = threading.Barrier(clients,timeout=16)

        def exercise(session):
            sid, label = session["session_id"], session["label"]
            with bridge(cmd,server.env,raw=True) as (send, _):
                tab = send("session.attach",session_id=sid)["view"]["windows"][0]
                block = tab["focused_block_id"]
                def method(value,**args):
                    return send("block.method",session_id=sid,block_id=block,method=value,args=args)
                def visible(marker):
                    for _ in range(60):
                        content = method("format",format="text",trim=True)["content"]
                        if marker in content:
                            assert not any(s["label"]+"." in content for s in sessions if s["session_id"]!=sid)
                            return
                        time.sleep(.015)
                    raise AssertionError(f"missing marker {marker}")
                for n in range(rounds):
                    marker=f"{label}.{n:03d} 界"
                    method("write",data=marker+"\r")
                    visible(marker)
                    send("block.close",session_id=sid,block_id=block,undoable_for_secs=60)
                    gate.wait()
                    result=send("client.undo_close")
                    assert (result["session_id"],result["window_id"],result["block_id"])==(sid,tab["window_id"],block)
                    visible(marker)
                    gate.wait()
        with ThreadPoolExecutor(max_workers=clients) as pool:
            list(pool.map(exercise,sessions))
        assert len(json.loads(server("ls","--json"))["sessions"])==clients
        print(f"{Path(exe).name} recovered the original terminal and output across {clients} clients and {rounds} rounds.")


if __name__=="__main__":
    check(SAURUS)
    if Path(REX).is_file():
        check(REX)
