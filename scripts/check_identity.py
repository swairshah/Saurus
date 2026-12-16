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
        print(f"Both clients reported the correct peer and server on {executable.split('/')[-1]}.")
