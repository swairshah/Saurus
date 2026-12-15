"""Exercise the client-mediated server calls with actual PTYs on both ends."""

import json
import os
import subprocess
import time
from compare import endpoint, REX, SAURUS
from reverse import bridge

CONFIG = r"""
rex.action{name="list",title="List",run=function(ctx)
 local names=rex.servers()
 local result=assert(rex.server("Lab").call("session.list",{}))
 return {names=names,label=result.sessions[1].label}
end}
rex.action{name="send",title="Send",run=function(ctx)
 assert(ctx.server=="Lab")
 local view=assert(rex.session.view{})
 assert(rex.block.call("com.superlogical.terminal","write",{data="routed-marker\r"}))
 return {sid=ctx.session_id,bid=ctx.block_id}
end}
rex.action{name="failed",title="Failed",run=function()
 local v,e=rex.server("Lab").session.list{}
 return {problem=e}
end}
"""


def cli(test):
    return [SAURUS, "-S", test.address, "--autostart=false"]


def run(test, *args):
    return subprocess.check_output(
        [*cli(test), *args], env=test.env, cwd=test.home, timeout=8
    )


def verify(left, right):
    with endpoint(left) as src, endpoint(right) as dst:
        run(src, "new", "source", "--shell=none", "--", "/bin/cat")
        v = json.loads(
            run(dst, "new", "destination", "--shell=none", "--json", "--", "/bin/cat")
        )
        sid = v["session_id"]
        bid = v["initial_windows"][0]["block_ids"][0]
        (src.home / "init.lua").write_text(CONFIG)
        run(src, "config", "reload")
        with (
            bridge(cli(src), src.env) as (send, wait),
            bridge(cli(dst), dst.env) as (remote, _),
        ):
            send("saurus.subscribe", label="Source")
            remote("saurus.subscribe", label="Destination")
            routes = [dict(name="Lab", id="target"), dict(name="Second", id="s2")]

            def route(method, expected, error=False):
                msg = wait(
                    lambda m: m["type"] == "event"
                    and m["payload"]["type"] == "client_call_requested"
                )
                req = msg["payload"]["payload"]
                assert req["server"] == "target" and req["method"] == method, req
                assert req["args"] == expected, req
                if error:
                    send(
                        "client.reply",
                        call_id=req["call_id"],
                        error={"code": "not_found", "message": "host went away"},
                    )
                else:
                    result = remote(method, **req["args"])
                    send("client.reply", call_id=req["call_id"], result=result)

            key = send.start("client.action", action="list", servers=routes)
            route("session.list", {})
            assert send.finish(key)["result"] == {
                "names": ["Lab", "Second"],
                "label": "destination",
            }
            key = send.start(
                "client.action",
                action="send",
                servers=routes,
                server="Lab",
                session_id=sid,
                block_id=bid,
            )
            route("session.view", dict(session_id=sid))
            route(
                "com.superlogical.terminal.write",
                dict(session_id=sid, block_id=bid, args={"data": "routed-marker\r"}),
            )
            assert send.finish(key)["result"] == dict(sid=sid, bid=bid)
            for _ in range(30):
                if b"routed-marker" in run(dst, "capture", "-b", bid, "--trim"):
                    break
                time.sleep(0.05)
            else:
                raise AssertionError("routed bytes did not reach the destination")
            key = send.start("client.action", action="failed", servers=routes)
            route("session.list", {}, error=True)
            assert send.finish(key)["result"]["problem"] == "host went away"
            for args in [
                dict(servers=[routes[0], routes[0]]),
                dict(server="unknown", servers=routes),
                dict(servers=[dict(id="no-name")]),
            ]:
                send.finish(
                    send.start("client.action", action="list", **args),
                    error="bad_request",
                )
        print(
            os.path.basename(left),
            "to",
            os.path.basename(right),
            "passed named host calls, focus routing, PTY write and error propagation.",
        )


if __name__ == "__main__":
    verify(SAURUS, SAURUS)
    if os.access(REX, os.X_OK):
        verify(SAURUS, REX)
        verify(REX, SAURUS)
