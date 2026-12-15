#!/usr/bin/env python3
"""Check host overlays on disposable local servers with no remote logins."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess

from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(server):
    with endpoint(server) as lab:

        def cli(*args):
            p = subprocess.run(
                [
                    SAURUS,
                    "-S",
                    lab.address,
                    "--autostart=false",
                    "hosts",
                    *args,
                    "--json",
                ],
                cwd=lab.home,
                env=lab.env,
                timeout=7,
                capture_output=True,
                text=True,
            )
            assert p.returncode == 0, p.stderr
            return json.loads(p.stdout)

        def api(method, **args):
            return json.loads(lab("api", "call", "hosts." + method, json.dumps(args)))

        def view():
            listing = api("list")
            body = json.dumps(
                listing["hosts"], separators=(",", ":"), ensure_ascii=False
            )
            assert sha256(body.encode()).hexdigest() == listing["hash"], listing
            return listing["hosts"]

        assert not view()
        source = (
            'rex.host{label="Studio",endpoint="ssh://office",icon="desktopcomputer"}\n'
        )
        (lab.home / "init.lua").write_text(source)
        lab("api", "call", "server.config_reload", "{}")
        (studio,) = view()
        assert studio["source"] == "init.lua:1" and studio["endpoints"] == [
            "ssh://office"
        ]
        key = studio["id"]
        cli(
            "edit",
            "STUDIO",
            "--label",
            "Bench",
            "--icon",
            "macmini",
            "--endpoint",
            "ssh://first",
            "--endpoint",
            "ssh://second",
        )
        (bench,) = view()
        assert (
            "source" not in bench and bench["label"] == "Bench" and bench["id"] == key
        )
        assert (
            bench["endpoints"] == ["ssh://first", "ssh://second"]
            and bench["icon"] == "macmini"
        )
        bench["extra"] = {"value": 9}
        initial = api("put", host=bench)
        assert initial == api("put", host=bench)
        cli("edit", "Bench", "--icon=")
        (bench,) = view()
        assert "icon" not in bench and bench["extra"]["value"] == 9
        cli("add", "alpha", "ssh://host", "unix:///tmp/example.sock", "--icon", "cloud")
        assert [h["label"] for h in view()] == ["alpha", "Bench"]
        try:
            api("put", host={"label": "ALPHA", "endpoints": ["ssh://another"]})
        except ValueError as error:
            assert "409" in str(error) and "conflict" in str(error)
        else:
            raise AssertionError("accepted duplicate")
        cli("remove", "bENCH")
        lab("api", "call", "server.config_reload", "{}")
        assert [h["label"] for h in view()] == ["alpha"]
        assert api("remove", id=key)["removed"] is False
        cli("remove", "alpha")
        assert not view()
        assert (lab.home / "init.lua").read_text() == source
        print(
            Path(server).name,
            "host edits, record extensions, hashes, order, Lua overrides and removal passed.",
        )


def fallback():
    with endpoint(SAURUS) as local, endpoint(SAURUS) as remote:
        command = [SAURUS, "--autostart=false"]

        def run(*args):
            return json.loads(
                subprocess.check_output(
                    [*command, *args, "--json"],
                    env=local.env,
                    cwd=local.home,
                    timeout=8,
                )
            )

        options = ["unix://" + str(local.home / "missing"), remote.address]
        with bridge(command, local.env) as (send, until):
            send("saurus.subscribe", label="Client")
            edited = run("hosts", "add", "Lab", *options)
            snap = until(
                lambda msg: msg.get("type") == "state" and msg["state"].get("hosts")
            )
            (item,) = snap["state"]["hosts"]
            assert (
                item["host_id"] == edited["host"]["id"] and item["endpoints"] == options
            )
        remote_status = json.loads(remote("api", "call", "server.status", "{}"))
        assert (
            run("-S", "LAB", "server", "status")["instance_id"]
            == remote_status["instance_id"]
        )
        run("-S", "Lab", "new", "once", "--shell=none", "--", "/bin/cat")
        assert not run("ls")["sessions"]
        sessions = json.loads(remote("api", "call", "session.list", "{}"))["sessions"]
        assert len(sessions) == 1 and sessions[0]["label"] == "once"
        print(
            "The desktop bridge received both addresses. CLI fallback created one remote PTY and no local PTY."
        )


if __name__ == "__main__":
    check(REX)
    check(SAURUS)
    fallback()
