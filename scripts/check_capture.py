#!/usr/bin/env python3
"""Compare libghostty terminal selections across both daemons."""
from compare import SAURUS, REX, endpoint
from reverse import bridge
import json
import subprocess
import sys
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


def whitespace(server):
    """Printed spaces and untouched cells have different capture semantics."""
    with endpoint(server) as lab:
        pane = json.loads(lab("new", "spaces", "--json", "--shell=none", "--", "/bin/sh", "-c",
                              r"printf 'word  \n\nnext  \n  \n \n\033]2;drawn\007'; exec /bin/cat"))
        sid = pane["session_id"]
        bid, = pane["initial_windows"][0]["block_ids"]
        result = {}
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)

            def terminal(name, **args):
                return send("block.method", session_id=sid, block_id=bid, method=name, args=args)

            for _ in range(150):
                if terminal("title").get("title") == "drawn":
                    break
                time.sleep(.01)
            else:
                raise TimeoutError("capture fixture did not draw")
            for y in (None, 0, 2, 3, 4, 5):
                for fmt in ("text", "vt", "html"):
                    for trim in (None, False, True):
                        args = {} if y is None else {"area": {"to": point(7, y)}}
                        if trim is not None:
                            args["trim"] = trim
                        content = terminal("format", format=fmt, **args)["content"]
                        result[y, fmt, trim] = content
                        if y is not None:
                            continue
                        options = [] if trim is None else ["--trim=" + str(trim).lower()]
                        expected = content if content.endswith("\n") else content + "\n"
                        for cli in (REX, SAURUS):
                            data = subprocess.check_output(
                                [cli, "-S", lab.address, "--autostart=false", "capture",
                                 "-b", bid, "--format", fmt, *options],
                                cwd=lab.home, env=lab.env, timeout=5)
                            assert data == expected.encode(), (cli, server, fmt, trim, data)
        return result


def large(server):
    """Force multiple pages with JSON escapes and multibyte UTF-8 at the boundaries."""
    with endpoint(server) as lab:
        line = '🌿α<&>"\\'*7
        text = (line + '\n') * 8200 + "DONE"
        code = r'import os,sys;sys.stdout.write((sys.argv[1]+"\n")*8200+"DONE\x1b]2;drawn\x07");sys.stdout.flush();os.read(0,1)'
        pane = json.loads(lab("new", "large", "--json", "--shell=none", "--", sys.executable, "-c", code, line))
        sid = pane["session_id"]
        bid, = pane["initial_windows"][0]["block_ids"]
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)
            for _ in range(500):
                if send("block.method", session_id=sid, block_id=bid, method="title", args={}).get("title") == "drawn":
                    break
                time.sleep(.01)
            else:
                raise TimeoutError("large capture did not draw")
        for cli, as_json in ((REX, False), (SAURUS, False), (SAURUS, True)):
            args = [cli, "-S", lab.address, "--autostart=false", "capture", "-b", bid, "--trim", "--unwrap"]
            data = subprocess.check_output(args + (["--json"] if as_json else []),
                                           cwd=lab.home, env=lab.env, timeout=12)
            actual = json.loads(data)["content"] if as_json else data.decode()
            want = text if as_json else text + "\n"
            assert actual == want, (server, cli, as_json, len(actual), len(want))


if __name__=="__main__":
    original=inspect(REX)
    local=inspect(SAURUS)
    diff=[k for k in original if original[k]!=local[k]]
    for k in diff:
        print(k,str(original[k])[:245],str(local[k])[:245])
    assert not diff,diff
    print(len(local),"capture comparisons and seven rejected selections matched.")
    spaces = whitespace(REX)
    assert spaces == whitespace(SAURUS)
    print(len(spaces), "whitespace comparisons and both CLIs' output matched on both servers.")
    large(REX)
    large(SAURUS)
    print("Both CLIs captured 8,200 lines of escaped Unicode and a final marker on both servers.")
