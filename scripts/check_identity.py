#!/usr/bin/env python3
"""Check actual peer credentials, server details and in-pane target resolution."""
import json
import os
import subprocess
import sys
import uuid
from compare import REX, SAURUS, endpoint
from reverse import bridge


def check_client_info(server):
    platform = "macos" if sys.platform == "darwin" else sys.platform
    for cli in (REX, SAURUS):
        data = subprocess.check_output(
            [cli, "-S", server.address, "--autostart=false", "client", "ls", "--json"],
            cwd=server.home, env=server.env, timeout=8)
        clients = json.loads(data)["clients"]
        info, = [row["info"] for row in clients if row["info"]["kind"] == "cli"]
        assert info["platform"] == platform and info["version"], info
    with bridge([SAURUS, "-S", server.address, "--autostart=false"], server.env) as (send, _):
        app, = send("client.list", kinds=["app"])["clients"]
        info = app["info"]
        assert info["platform"] == platform and info["name"] == "Saurus", info
        assert send("client.inspect", client_id=app["client_id"])["client"]["info"] == info
        assert not send("client.list", kinds=["gui"])["clients"]


def check_label_events(server):
    cmd = [SAURUS, "-S", server.address, "--autostart=false"]
    with bridge(cmd, server.env, raw=True) as (watch, until), bridge(cmd, server.env, raw=True) as (send, _):
        watch("session.attach_all", event_scope="all")
        label = "é" * 32
        send("client.set_label", label="  " + label + "\n")
        send("client.set_label", label=label)
        for invalid, reason in [(label + "x", "64 bytes"), ("a\nb", "U+000A")]:
            error = send.finish(send.start("client.set_label", label=invalid), error="bad_request")
            assert reason in error["message"], error
        client, = [c for c in watch("client.list")["clients"] if c["info"].get("label") == label]
        send("client.set_label", label=" ")
        send("client.set_label", label="")
        # Drain the observer through a reply on the same connection.
        end = watch.start("client.inspect", client_id=client["client_id"])
        changes = []
        while True:
            message = until(lambda _: True)
            payload = message.get("payload", {})
            if message.get("id") == end:
                assert "label" not in payload["client"]["info"]
                break
            if payload.get("type") == "client_changed":
                changed = payload["payload"]["client"]
                assert changed["client_id"] == client["client_id"]
                changes.append(changed["info"].get("label"))
        assert changes == [label, None], changes


def check_default_target(server):
    cmd = [SAURUS, "-S", server.address, "--autostart=false"]
    with bridge(cmd, server.env, raw=True) as (query, _):
        def resolve(**context):
            return query("target.resolve", queries=[""], kinds=["client"], context=context)["results"][0]

        assert resolve()["reason"] == "no app client is connected"
        with bridge(cmd, server.env) as (first, _), bridge(cmd, server.env) as (second, _):
            session = json.loads(server("new", "Target", "--json", "--shell=none", "--", "/bin/cat"))
            sid = session["session_id"]
            block = session["initial_windows"][0]["block_ids"][0]
            first_id = first("session.attach", session_id=sid)["client_id"]
            second_id = second("session.attach", session_id=sid)["client_id"]
            first("session.own_block", session_id=sid, block_ids=[block])
            assert first("session.list_blocks", session_id=sid)["blocks"][0]["owner"] == first_id
            for context in ({}, dict(session_id=sid), dict(block_id=block), dict(client_id="client:" + str(uuid.uuid4()))):
                result = resolve(**context)
                assert result["status"] == "ambiguous" and result["reason"] == "multiple app clients are connected"
                assert {c["client_id"] for c in result["candidates"]} == {first_id, second_id}
            assert resolve(client_id=second_id, block_id=block)["target"]["client_id"] == second_id


def query(binary, server, local=False, structured=True):
    args = [binary, "--autostart=false"]
    if not local:
        args.extend(["-S", server.address])
    args.append("whoami")
    if structured:
        args.append("--json")
    with subprocess.Popen(args, cwd=server.home, env=server.env, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True) as client:
        out, err = client.communicate(timeout=8)
        assert client.returncode == 0, err
        if not structured:
            return out
        data = json.loads(out)
        principal = data.pop("principal")
        assert principal == {"kind": "peer", "transport": "unix", "display": f"uid {os.getuid()}",
                             "uid": os.getuid(), "gid": os.getgid(), "pid": client.pid}, principal
        assert data["account"] and isinstance(data["account"], str)
        assert data["api_revision"] == 41 and data["pid"] != client.pid
        assert data["endpoint"] == server.address
        assert data["tailscale"]["state"] == "disabled"
        assert not data["exit_empty"]
        return data


for executable in (SAURUS, REX):
    with endpoint(executable) as server:
        check_client_info(server)
        check_label_events(server)
        native = query(SAURUS, server)
        other = query(REX, server)
        assert native == other, (native, other)
        assert native["session_count"] == 0
        for key in ("host_id", "instance_id"):
            uuid.UUID(native[key])
        server("new", "identity", "--shell=none", "--", "/bin/cat")
        block = json.loads(server("block", "ls", "-s", "identity", "--json"))["blocks"][0]
        block["session_id"] = json.loads(server("ls", "--json"))["sessions"][0]["session_id"]
        server.env["SAURUS_BLOCK"] = block["block_id"]
        local = query(SAURUS, server, local=True)
        for key in ("session_id", "window_id", "block_id"):
            assert local[key] == block[key]
        assert local["session_count"] == 1
        assert "block_id" not in query(SAURUS, server)
        text = query(SAURUS, server, local=True, structured=False)
        assert "listener: " + server.address in text and "block: " + local["block_id"] in text
        check_default_target(server)
        print(f"Both clients reported the correct peer and server on {executable.split('/')[-1]}.")
