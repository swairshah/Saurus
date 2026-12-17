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
rex.action{name="unknown",title="Unknown",run=function()
 local v,e=rex.server("Lab").session.new_spilt{}
 return {problem=e}
end}
rex.action{name="inspect",title="Inspect",run=function(ctx,args)
 local block=args.explicit and rex.server("Lab").block or rex.block
 local pane=assert(block(args.id,args.creator))
 if args.explicit then assert(pane:process{}) else assert(pane:process()) end
 return {sid=pane.session_id,bid=pane.id}
end}
rex.action{name="target_defaults",title="Target Defaults",run=function(ctx)
 local pane=assert(rex.block())
 local lab=rex.server("Lab")
 assert(lab.session.view{})
 assert(lab.session.describe_block{block_id=pane})
 assert(lab.block.call("com.superlogical.terminal","process",{block_id=pane}))
 assert(lab.block.call("com.superlogical.terminal","process",{block_id=pane.id}))
 return "ok"
end}
rex.action{name="command",title="Command",run=function(ctx,args)
 local v,e=rex.exec.session({"/bin/sh","-c",args.code},{
   block=ctx.block_id,interactive=true,env={PAGER="cat",DROP_ME=false,JOB_TEXT="a $b 'c'"},
   timeout=args.timeout or 3,max_bytes=args.limit or 4096})
 return {value=v,problem=e}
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
        project = dst.home / "job's directory"
        project.mkdir()
        (project / "label").write_text("remote")
        (dst.home / ".zshrc").write_text(
            'echo "startup banner"\nexport PAGER=less DROP_ME=unwanted STARTED=interactive\n'
        )
        v = json.loads(
            run(dst, "new", "destination", "-c", str(project), "--shell=none", "--json", "--", "/bin/cat")
        )
        sid = v["session_id"]
        bid = v["initial_windows"][0]["block_ids"][0]
        run(dst, "block", "rename", bid, "target")
        (src.home / "init.lua").write_text(CONFIG)
        run(src, "config", "reload")
        with (
            bridge(cli(src), src.env) as (send, wait),
            bridge(cli(dst), dst.env) as (remote, _),
        ):
            send("saurus.subscribe", label="Source")
            remote("saurus.subscribe", label="Destination")
            routes = [dict(name="Lab", id="target"), dict(name="Second", id="s2")]

            def route(method, expected, error=None, response=None):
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
                        error=error,
                    )
                else:
                    result = remote(method, **req["args"]) if response is None else response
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
            route("session.list", {}, error={"code": "not_found", "message": "host went away"})
            assert send.finish(key)["result"]["problem"] == "host went away"
            # A failure relayed by another client is an ordinary return
            # value, even if the destination doesn't implement this method.
            key = send.start("client.action", action="unknown", servers=routes)
            route("session.new_spilt", {}, error={"code": "method_not_found", "message": "no handler"})
            assert send.finish(key)["result"]["problem"] == "no handler"

            # The current pane already has a canonical session and block ID.
            # Only label lookups should require another trip to the remote.
            focus = dict(session_id=sid, block_id=bid)
            for args in [{}, dict(explicit=True, id="target"),
                         dict(id=bid, creator="com.superlogical.terminal")]:
                key = send.start(
                    "client.action", action="inspect", args=args,
                    server="Lab", servers=routes, **focus,
                )
                if args.get("id") == "target":
                    route("target.resolve", dict(kinds=["block"], queries=["target"], context=focus))
                if "creator" in args:
                    route("com.superlogical.terminal.process", focus)
                else:
                    params = dict(method="process", **focus)
                    if args.get("explicit"):
                        params["args"] = {}
                    route("block.method", params)
                assert send.finish(key)["result"] == dict(sid=sid, bid=bid)

            # The named host inherits IDs only when it is already selected.
            # A block handle may supply its own session on either route.
            for selected in ("Lab", "Second"):
                key = send.start("client.action", action="target_defaults", server=selected,
                                 servers=routes, **focus)
                inherited = {"session_id": sid} if selected == "Lab" else {}
                route("session.view", inherited, response={})
                route("session.describe_block", focus)
                route("com.superlogical.terminal.process", dict(args={}, **focus))
                route("com.superlogical.terminal.process", dict(args={}, block_id=bid, **inherited),
                      response={})
                assert send.finish(key)["result"] == "ok"

            def command(**args):
                key = send.start(
                    "client.action", action="command", args=args,
                    server="Lab", servers=routes, session_id=sid, block_id=bid,
                )
                temporary = None
                closed = False
                while True:
                    event = wait(lambda msg: (
                        msg["type"] == "response" and msg["id"] == key
                        or msg["type"] == "event" and msg["payload"]["type"] == "client_call_requested"
                    ))
                    if event["type"] == "response":
                        assert closed and not event.get("error"), event
                        rows = json.loads(run(dst, "block", "ls", "-s", sid, "--json"))["blocks"]
                        assert [row["block_id"] for row in rows] == [bid], rows
                        return event["payload"]["result"]["value"]
                    request = event["payload"]["payload"]
                    method, payload = request["method"], request["args"]
                    assert request["server"] == "target"
                    if method != "server.version":
                        assert payload["session_id"] == sid
                    if method == "block.close":
                        assert temporary and payload["block_id"] == temporary != bid
                        closed = True
                    answer = remote(method, **payload)
                    if method == "session.new_block":
                        assert not temporary and payload["label"] == "exec"
                        temporary = answer["block_id"]
                        view = remote("session.view", session_id=sid)
                        assert temporary not in json.dumps(view["windows"])
                    send("client.reply", call_id=request["call_id"], result=answer)

            status = command(code=r'''test -t 0 && test -t 1 || exit 7
printf "\033[32m%s/%s/%s/%s/%s\033[0m\n" "$(cat label)" "$PAGER" "$STARTED" "$DROP_ME" "$JOB_TEXT"
exit 3''')
            assert status == dict(code=3, ok=False, output="remote/cat/interactive//a $b 'c'"), status
            short = command(code="printf abcdef", limit=4)
            assert short == dict(code=0, ok=True, output="abcd", truncated=True), short
            late = command(code="printf partial; sleep 3", timeout=0.4)
            assert late == dict(code=-1, ok=False, timed_out=True, output="partial"), late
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
            "passed named host calls, focus routing, PTY writes, detached jobs, timeouts and cleanup.",
        )


if __name__ == "__main__":
    verify(SAURUS, SAURUS)
    if os.access(REX, os.X_OK):
        verify(SAURUS, REX)
        verify(REX, SAURUS)
        verify(REX, REX)
