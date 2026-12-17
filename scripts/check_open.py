#!/usr/bin/env python3
"""Inspect open requests on test bridges. No app or browser is launched."""
from compare import REX, SAURUS, endpoint
from reverse import bridge
from pathlib import Path
import subprocess
import time


def verify(server, binary):
    with endpoint(server) as s:
        flags = ["-S", s.address, "--autostart=false"]
        client = [SAURUS, *flags]
        sample = s.home/"a test's #1.txt"
        sample.write_text("example")
        urls = ["https://example.invalid/sample", "http://localhost:29101/path"]
        with bridge(client,s.env) as (send,wait):
            send("saurus.subscribe", label="Reader")
            wait(lambda m:m.get("type")=="state")
            apps=send("client.list", kinds=["app"])["clients"]
            target=apps[0]["client_id"]
            def check(command, expected):
                with subprocess.Popen(command, cwd=s.home, env=s.env, stdout=subprocess.PIPE,stderr=subprocess.PIPE) as p:
                    try:
                        for url in expected:
                            msg = wait(lambda m:m.get("type")=="event" and m["payload"]["type"]=="client_perform_requested")
                            data = msg["payload"]["payload"]
                            assert data["action"]=="client.url.open" and data["origin"]=="cli"
                            assert data["args"]=={"url":url},(data["args"],url)
                            send("client.reply",call_id=data["call_id"], result=None)
                        out,err=p.communicate(timeout=5)
                        assert p.returncode==0 and not out,err[:350]
                    finally:
                        if p.poll() is None:
                            p.terminate()
            check([binary,*flags,"open",*urls,sample.name],urls+[sample.resolve().as_uri()])
            with bridge(client,s.env) as (second,until):
                second("saurus.subscribe",label="Other")
                until(lambda m:m.get("type")=="state")
                check([binary,*flags,"-C",target,"open",urls[0]],urls[:1])
                if binary == SAURUS:
                    p=subprocess.run([binary,*flags,"open",urls[0]],cwd=s.home,env=s.env,capture_output=True,timeout=4)
                    assert p.returncode!=0
            if binary == SAURUS:
                # The departed desktop remains inspectable during recovery.
                # It must not make the sole live recipient ambiguous.
                for _ in range(100):
                    rows = send("client.list", kinds=["app"])["clients"]
                    if any(row.get("connection_state") == "lost" for row in rows):
                        break
                    time.sleep(.02)
                assert sorted(row["connection_state"] for row in rows) == ["connected", "lost"]
                check([str(Path(SAURUS).with_name("saurus-open")),urls[0]],urls[:1])
            print(f"{Path(binary).name} → {Path(server).name} passed link, file and explicit client routing.")


for srv in [SAURUS,REX]:
    for app in [SAURUS,REX]:
        verify(srv,app)
