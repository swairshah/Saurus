#!/usr/bin/env python3
"""Undo and floating layer checks with independent, persistent clients."""
from base64 import b64decode
from compare import endpoint, REX, SAURUS
from reverse import bridge
import json
import time


def check(exe):
    with endpoint(exe) as call:
        cmd = [SAURUS,"-S",call.address,"--autostart=false"]
        call("new","history","--shell=none","--","/bin/cat")
        sid = json.loads(call("ls","--json"))["sessions"][0]["session_id"]
        first = json.loads(call("block","ls","-s",sid,"--json"))["blocks"][0]["block_id"]
        call("split","-b",first,"--shell=none","--","/bin/cat")
        with bridge(cmd, call.env, raw=True) as (a,events), bridge(cmd,call.env,raw=True) as (b,_):
            def view():
                return a("session.view",session_id=sid)
            def blocks():
                return [row["block_id"] for row in a("session.list_blocks",session_id=sid).get("blocks",[])]
            def empty(peer):
                peer.finish(peer.start("client.undo_close"),"not_found")
            def undo():
                info=a("client.undo_close")
                assert info["session_id"]==sid and info["window_id"]==wid,info
                return info["block_id"]
            v=a("session.attach",session_id=sid)["view"]
            b("session.attach",session_id=sid)
            wid=v["windows"][0]["window_id"]
            second=next(k for k in blocks() if k!=first)
            call("send","-b",first,"--submit","before-undo")
            time.sleep(.1)
            a("block.close",session_id=sid,block_id=first,undoable_for_secs=20)
            empty(b)
            assert view()["windows"][0]["focused_block_id"]==second
            assert undo()==first
            assert "before-undo" in call("capture","-b",first,"--trim")
            assert view()["windows"][0]["focused_block_id"]==first
            empty(a)
            a("block.close",session_id=sid,block_id=first,undoable_for_secs=20)
            a.finish(a.start("block.close",session_id=sid,block_id=second,keep_last=True),"bad_request")
            a("session.close_window",session_id=sid,window_id=wid,undoable_for_secs=20)
            assert not view().get("windows")
            assert undo()==second
            assert undo()==first
            a("block.close",session_id=sid,block_id=first,undoable_for_secs=20)
            a("session.destroy",session_id=sid,undoable_for_secs=20)
            assert not b("session.list").get("sessions")
            empty(b)
            assert undo()==second
            a("session.attach",session_id=sid)
            assert undo()==first
            assert set(blocks())=={first,second}
            tiled=view()["windows"][0]["layers"][0]["layer_id"]
            a.finish(a.start("session.set_layer_state",session_id=sid,layer_id=tiled,state="minimized"),"bad_request")
            a("session.float_block",session_id=sid,block_id=first,bounds=[0.1,0.1,0.35,0.35])
            layer=next(r for r in view()["windows"][0]["layers"] if r["kind"]=="floating")
            lid=layer["layer_id"]
            def state(value,focus=False):
                return a("session.set_layer_state",session_id=sid,layer_id=lid,state=value,focus=focus)
            a("session.focus_block",session_id=sid,block_id=first)
            a.finish(a.start("session.set_layer_state",session_id=sid,layer_id=lid,state="minimized",focus=True),"bad_request")
            state("minimized")
            live=view()["windows"][0]
            assert live["focused_block_id"]==second and any(layer.get("state")=="minimized" for layer in live["layers"])
            state("normal")
            assert view()["windows"][0]["focused_block_id"]==second
            state("normal",True)
            assert view()["windows"][0]["focused_block_id"]==first
            a("block.close",session_id=sid,block_id=first,undoable_for_secs=1)
            time.sleep(1.2)
            empty(a)
            a("session.close_window",session_id=sid,window_id=wid,undoable_for_secs=60)
            a("session.detach",session_id=sid)
            empty(a)
            print(exe.split("/")[-1],"passed per-client undo, retained output, nested closes, floating layers, timeout and detach.")


def desktop(exe):
    with endpoint(exe) as call:
        cmd = [SAURUS,"-S",call.address,"--autostart=false"]
        call("new","desktop","--shell=none","--","/bin/cat")
        sid = json.loads(call("ls","--json"))["sessions"][0]["session_id"]
        first = json.loads(call("block","ls","-s",sid,"--json"))["blocks"][0]["block_id"]
        call("send","-b",first,"--submit","desktop-reopen")
        with bridge(cmd,call.env) as (send,until):
            send("saurus.subscribe", label="Desktop undo")
            until(lambda m:m.get("type")=="state" and m["state"]["sessions"])
            def watch():
                send("saurus.watch",blocks=[first])
                msg=until(lambda m:m.get("type")=="replay" and m["block_id"]==first)
                assert b"desktop-reopen" in b64decode(msg["data"])
            watch()
            send("block.close",block_id=first,undoable_for_secs=60,keep_session=True)
            until(lambda m:m.get("type")=="state" and not m["state"]["sessions"][0].get("windows"))
            send("saurus.watch",blocks=[])
            assert send("client.undo_close")["block_id"]==first
            until(lambda m:m.get("type")=="state" and m["state"]["sessions"][0].get("windows"))
            watch()
            send("block.method",block_id=first,method="write",args={"data":"after-reopen\\r"})
            until(lambda m:m.get("type")=="output" and b"after-reopen" in b64decode(m["data"]))
            print(exe.split("/")[-1],"reopened the desktop stream with its original contents and live input.")


if __name__=="__main__":
    for binary in [REX,SAURUS]:
        check(binary)
        desktop(binary)
