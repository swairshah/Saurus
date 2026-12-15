#!/usr/bin/env python3
"""Compare libghostty terminal selections across both daemons."""
from compare import SAURUS, REX, endpoint
from reverse import bridge
import json
import time

def point(x, y, tag="active"):
    return {"tag":tag,"x":x,"y":y}


def inspect(executable):
    result={}
    with endpoint(executable) as call:
        script=r"""printf 'abcd\nefgh\n\033[31mred\033[0m and <tags> 界'; read line
i=0
while test $i -lt 30; do printf '\nrow%02d' "$i"; i=$((i+1)); done
printf '\n%083d!' 1
cat"""
        call("new","selection","--shell=none","--","/bin/sh","-c",script)
        sid=json.loads(call("ls","--json"))["sessions"][0]["session_id"]
        cmd = [SAURUS,"-S",call.address,"--autostart=false"]
        with bridge(cmd,call.env,raw=True) as (send,_):
            block=send("session.attach",session_id=sid)["view"]["windows"][0]["focused_block_id"]
            def format_(args,error=None):
                token=send.start("block.method",session_id=sid,block_id=block,method="format",args=args)
                return send.finish(token,error)
            def wait_for(needle):
                for _ in range(100):
                    if needle in format_({"trim":True})["content"]:
                        return
                    time.sleep(.03)
                raise AssertionError("terminal did not print expected output")
            wait_for("界")
            for idx,area in enumerate([{},{"from":point(1,0),"to":point(2,1),"rectangle":True},
                                        {"from":point(2,1),"to":point(1,0)},
                                        {"from":point(2,1),"to":"cursor"},
                                        {"to":{"tag":"screen","x":2}},
                                        {"from":point(0,2),"to":point(2,2)}]):
                for fmt in ("text","vt","html"):
                    result[fmt+str(idx)]=format_({"format":fmt,"area":area,"trim":True})
            for args in [{"format":"plain"},{"max_bytes":-1},{"area":{"from":"not-a-point"}},
                         {"area":{"from":{}}},{"area":{"from":point(4,0,"history")}},
                         {"area":{"to":point(0,99)}},{"area":{"to":point(81,0)}}]:
                format_(args,"bad_request")
            extras = ("palette", "modes", "scrolling_region", "tabstops", "pwd", "keyboard",
                      "cursor", "style", "hyperlink", "protection", "kitty_keyboard", "charsets")
            for name in extras:
                result[name] = format_({"format":"vt","trim":True,"extra_"+name:True})
            all_options = {"extra_"+name:True for name in extras}
            for fmt in ("text","vt","html"):
                result[fmt+"-all"] = format_({"format":fmt,"trim":True,**all_options})
            result["paged"]=format_({"max_bytes":6})
            result["unpaged"]=format_({"max_bytes":512})
            send("block.method",session_id=sid,block_id=block,method="write",args={"data":"\r"})
            wait_for("1!")
            for idx,area in enumerate([{"from":point(0,0,"history"),"to":point(2,1,"history")},
                                       {"from":point(0,0),"to":"cursor"},
                                       {"from":point(0,0,"screen"),"to":point(2,1)}]):
                result["history"+str(idx)]=format_({"area":area,"trim":True})
            for unwrap in (True,False):
                result["unwrap"+str(unwrap)]=format_({"unwrap":unwrap,"trim":True})
        assert "0"*79+"0001!" in result["unwrapTrue"]["content"]
    return result


if __name__=="__main__":
    original=inspect(REX)
    local=inspect(SAURUS)
    diff=[k for k in original if original[k]!=local[k]]
    for k in diff:
        print(k,str(original[k])[:245],str(local[k])[:245])
    assert not diff,diff
    print(len(local),"capture comparisons and seven rejected selections matched.")
