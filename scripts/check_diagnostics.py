#!/usr/bin/env python3
"""Use the diagnostics stream against a private instance of each server."""

import json
from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint
from reverse import bridge


def verify(send, until, create):
    assert not send("session.attach_all", event_scope="all").get("sessions")
    version = send("server.version")
    assert version["api_revision"] == 41, version
    sid = create()
    event = until(lambda m: m.get("type") == "event" and m["payload"]["type"] == "session_created")
    assert event["payload"]["payload"]["session"]["session_id"] == sid, event
    assert any(row["session_id"] == sid for row in send("session.list")["sessions"])
    assert isinstance(send("client.list", session_id=sid).get("clients", []), list)
    bad = send.start("session.attach_all", event_scope="invalid")
    error = until(lambda m: m.get("type") == "response" and m["id"] == bad)
    assert error["error"]["message"], error
    assert send("server.version") == version


def check(binary):
    with endpoint(binary) as lab:
        cmd = [SAURUS, "-S", lab.address, "--autostart=false"]

        def create():
            out = subprocess.check_output(
                [*cmd, "new", "diagnostics", "--shell=none", "--json", "--", "/bin/cat"],
                cwd=lab.home, env=lab.env, timeout=8,
            )
            return json.loads(out)["session_id"]

        with bridge(cmd, lab.env, raw=True) as (send, until):
            verify(send, until, create)
    print(f"{Path(binary).name} diagnostics subscription, requests, events and errors passed.")


if __name__ == "__main__":
    check(SAURUS)
    if Path(REX).is_file():
        check(REX)
