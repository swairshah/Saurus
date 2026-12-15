"""Check live prompt routing on both servers with two Saurus desktop bridges."""

import os
import subprocess
import json
from compare import endpoint, REX, SAURUS
from reverse import bridge

CONFIG = r"""
local function answer(x,why,detail)
  return {got=x,why=why,failed=detail~=nil}
end
local seq=0
rex.action{name="ask",title="Exact Text",run=function(ctx,args)
  local client=ctx.client_id
  local x,y,z=rex.ui.input{title="Exact text",value="begin",placeholder="hint",confirm="Accept",timeout=5}
  assert(client==ctx.client_id)
  local result=answer(x,y,z)
  result.seq=seq
  return result
end}
rex.action{name="other",title="Other",run=function() seq=seq+1;return seq end}
rex.action{name="many",title="Many",run=function()
 return answer(rex.ui.pick{title="Choose",multiple=true,items={"Apple",
   {id="pear",title="Pear",subtitle="sweet",selected=true,detail="more",icon="folder"},"Berry"},timeout=5})
end}
rex.action{name="one",title="One",run=function()
 return answer(rex.ui.pick{title="Pick",allow_other=true,items={"Apple","Pear","Berry"},timeout=5})
end}
rex.action{name="brief",title="Brief",run=function()
 return answer(rex.ui.input{title="Quick",timeout=0.25})
end}
rex.action{name="nested",title="Nested",run=function() return rex.invoke("ask") end}
rex.action{name="wrong",title="Bad",run=function() return rex.ui.pick{title="Pick",items={"dup","dup"}} end}
"""


def run(server):
    with endpoint(server) as test:
        cli = [SAURUS, "-S", test.address, "--autostart=false"]

        def call(*args):
            return subprocess.check_output(
                [*cli, *args], env=test.env, cwd=test.home, timeout=7
            )

        call("new", "lab", "--shell=none", "--", "/bin/cat")
        (test.home / "init.lua").write_text(CONFIG)
        call("config", "reload")

        def event(wait, kind="requested"):
            msg = wait(
                lambda m: m["type"] == "event"
                and m["payload"]["type"] == "client_prompt_" + kind
            )
            return msg["payload"]["payload"]

        assert json.loads(call("do", "ask"))["why"] == "no_client"
        with bridge(cli, test.env) as (first, one):
            first("saurus.subscribe", label="First")
            state = one(lambda m: m["type"] == "state")
            assert state["config"]["actions"]["ask"]["title"] == "Exact Text"
            with bridge(cli, test.env) as (second, two):
                second("saurus.subscribe", label="Second")
                key = first.start("client.action", action="ask")
                a = event(one)
                b = event(two)
                assert (
                    a["prompt"]
                    == b["prompt"]
                    == dict(
                        kind="input",
                        title="Exact text",
                        value="begin",
                        placeholder="hint",
                        confirm="Accept",
                    )
                )
                assert a["timeout_ms"] == 5000
                assert second("client.action", action="other")["result"] == 1
                resumed = first("client.action", action="other")
                assert resumed["result"] == 2 and resumed.get("ordered_after"), resumed
                assert second("client.action", action="ask")["result"]["why"] == "busy"
                second("client.reply", call_id=b["call_id"], result={"text": " a 界 "})
                assert event(one, "ended") == dict(
                    call_id=a["call_id"], reason="answered"
                )
                assert first.finish(key)["result"] == {
                    "got": " a 界 ",
                    "failed": False,
                    "seq": 2,
                }
                first.finish(
                    first.start(
                        "client.reply", call_id=a["call_id"], result={"text": "late"}
                    ),
                    error="not_found",
                )
                key = second.start("client.action", action="many")
                a, b = event(one), event(two)
                assert a["prompt"]["items"][1] == dict(
                    id="pear",
                    title="Pear",
                    subtitle="sweet",
                    icon="folder",
                    detail="more",
                    selected=True,
                )
                for invalid in (
                    {"ids": ["bad"]},
                    {"ids": ["pear", "pear"]},
                    {"text": "Apple"},
                ):
                    first.finish(
                        first.start(
                            "client.reply", call_id=a["call_id"], result=invalid
                        ),
                        error="bad_request",
                    )
                first(
                    "client.reply",
                    call_id=a["call_id"],
                    result={"ids": ["Berry", "pear"]},
                )
                assert event(two, "ended")["reason"] == "answered"
                assert second.finish(key)["result"]["got"] == ["pear", "Berry"]
                key = first.start("client.action", action="one")
                a, b = event(one), event(two)
                first("client.reply", call_id=a["call_id"], result={"text": "typed"})
                assert event(two, "ended")["reason"] == "answered"
                assert first.finish(key)["result"]["got"] == {"text": "typed"}
                key = first.start("client.action", action="ask")
                a, b = event(one), event(two)
                second("client.reply", call_id=b["call_id"], result={"cancelled": True})
                assert event(one, "ended")["reason"] == "answered"
                assert first.finish(key)["result"]["why"] == "cancelled"
                clients = first("client.list", kinds=["app"])["clients"]
                target = next(
                    c["client_id"]
                    for c in clients
                    if c["info"].get("label") == "Second"
                )
                requester = next(
                    c["client_id"] for c in clients if c["info"].get("label") == "First"
                )
                assert (
                    first("client.inspect", client_id=target)["client"]["info"]["label"]
                    == "Second"
                )

                def request(**args):
                    return first.start(
                        "client.perform", client_id=target, action="pane.split", **args
                    )

                def asked():
                    return two(
                        lambda m: m["type"] == "event"
                        and m["payload"]["type"] == "client_perform_requested"
                    )["payload"]["payload"]

                key = request(args={"direction": "right"}, origin="cli")
                call1 = asked()
                assert (
                    call1["args"]["direction"] == "right" and call1["origin"] == "cli"
                )
                assert call1["requester"]["client_id"] == requester
                nextkey = request(timeout_ms=300)
                first.finish(
                    first.start("client.reply", call_id=call1["call_id"], result=None),
                    error="not_found",
                )
                second("client.reply", call_id=call1["call_id"], result={"done": True})
                assert first.finish(key) == {
                    "performed_by": target,
                    "result": {"done": True},
                }
                call2 = asked()
                assert call1["call_id"] != call2["call_id"]
                second(
                    "client.reply",
                    call_id=call2["call_id"],
                    error={"code": "refused", "message": "declined"},
                )
                assert first.finish(nextkey, error="refused")["message"].endswith(
                    "declined"
                )
                key = request(timeout_ms=125)
                call3 = asked()
                first.finish(key, error="timeout")
                second.finish(
                    second.start("client.reply", call_id=call3["call_id"], result=None),
                    error="not_found",
                )
                key = first.start("client.action", action="ask")
                a, b = event(one), event(two)
                waiting = request()
                asked()
            first.finish(waiting, error="client_unavailable")
            first("client.reply", call_id=a["call_id"], result={"text": ""})
            assert first.finish(key)["result"]["got"] == ""
            key = first.start("client.action", action="brief")
            a = event(one)
            assert event(one, "ended")["reason"] == "timeout"
            assert first.finish(key)["result"]["why"] == "timeout"
            assert first("client.action", action="nested")["result"]["why"] == "failed"
            first.finish(first.start("client.action", action="wrong"), error="internal")
            key = first.start("client.action", action="ask")
            pending = event(one)
            call("config", "reload")
            # The failure and the end event can be delivered in either order.
            # Collect the correlated error first, leaving any event in history.
            first.finish(key, error="conflict")
            assert event(one, "ended") == dict(call_id=pending["call_id"], reason="cancelled")
        print(
            server.split("/")[-1],
            "passed two-client prompts, action queues, validation, ordering, cancellation, refusal, disconnect, timeout and reload checks.",
        )


if __name__ == "__main__":
    run(SAURUS)
    if os.access(REX, os.X_OK):
        run(REX)
