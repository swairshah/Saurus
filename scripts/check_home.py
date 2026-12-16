#!/usr/bin/env python3
"""Compare the two CLIs using fresh directories and temporary Unix socket aliases."""

from pathlib import Path
from tempfile import TemporaryDirectory
import json
import subprocess

from compare import REX, SAURUS, endpoint


def rows(lab):
    return json.loads(lab("api", "call", "hosts.list", "{}"))["hosts"]


def scenario(client, server):
    with TemporaryDirectory(dir="/tmp", prefix="saurus-house.") as tmp, \
            endpoint(SAURUS) as local, endpoint(server) as remote:
        base = Path(tmp)
        (base / "rex").mkdir()
        (base / "rex/server.sock").symlink_to(local.home / "server.sock")
        alias = base / "studio.sock"
        alias.symlink_to(remote.home / "server.sock")
        address = "unix://" + str(alias)
        away = "unix://" + str(base / "missing")
        env = dict(local.env, HOME=tmp, XDG_CONFIG_HOME=tmp, XDG_RUNTIME_DIR=tmp,
                   XDG_DATA_HOME=tmp, XDG_STATE_HOME=tmp, TMPDIR=tmp,
                   SAURUS_HOME=str(base / "saurus"))

        def run(*args, fail=False, extra=None):
            result = subprocess.run([client, "--autostart=false", "--timeout=2s", *args],
                                    capture_output=True, cwd=tmp, env=dict(env, **(extra or {})),
                                    timeout=9, text=True)
            assert (result.returncode != 0) == fail, (args, result.stderr[:400])
            return result.stdout

        def get(*args, extra=None):
            return json.loads(run(*args, "--json", extra=extra))

        def directory():
            response = get("hosts", "list")
            return response, {entry["host"]["label"]: entry for entry in response["hosts"]}

        home = get("home")
        assert home["home"]["this_machine"] and home["home"]["source"] == "default"
        assert home["principal"]["transport"] == "unix" and home["config"]["generation"] >= 1
        path = base / "Studio One" / "server.sock"
        path.parent.mkdir()
        path.symlink_to(remote.home / "server.sock")
        remote("new", "Only on Studio", "--shell=none", "--", "/bin/cat")
        expected = json.loads(remote("ls", "--json"))["sessions"][0]["session_id"]
        run("hosts", "add", "Jump", str(path))
        assert rows(local)[0]["endpoints"] == [str(path)]
        check = get("hosts", "check", "Jump")["hosts"][0]
        assert check["status"] == "reachable" and check["endpoint"] == str(path), check
        for target in (str(path), "Jump", "unix://" + str(path)):
            sessions = get("-S", target, "ls")["sessions"]
            assert [s["session_id"] for s in sessions] == [expected]
        path.unlink()
        run("-S", str(path), "ls", fail=True)
        assert not path.exists()
        run("hosts", "remove", "Jump")
        run("hosts", "add", "Shared", local.address)
        run("home", "set", address, "--label", "Studio")
        info = get("home")
        assert info["home"]["host_id"] == json.loads(remote("api", "call", "server.status", "{}"))["host_id"]
        assert info["home"]["label"] == "Studio" and info["home"]["source"] == "file"
        run("home", "set", away, fail=True)
        assert get("home")["home"] == info["home"]
        override = {"REX_HOME" if client == REX else "SAURUS_HOME_SERVER": local.address}
        assert get("home", extra=override)["home"]["source"] == "env"
        run("home", "unset", extra=override, fail=True)
        run("hosts", "add", "Desk", local.address, "--icon", "macmini")
        run("hosts", "add", "Away", away)
        remote("api", "call", "hosts.put", json.dumps(
            {"host": {"label": "SHARED", "endpoints": [address]}}))
        view, hosts = directory()
        assert view["home"]["reached"] and view["warnings"]
        assert list(hosts) == ["Away", "Desk", "Shared"], view
        assert hosts["Shared"]["from"] == "this_machine" and hosts["Desk"]["from"] == "home"
        check = get("hosts", "check", "dESk", "AWAY")["hosts"]
        by_label = {item["label"]: item for item in check}
        assert by_label["Desk"]["status"] == "reachable" and by_label["Desk"]["endpoint"] == local.address
        assert by_label["Away"]["status"] == "unreachable_from_here"
        assert by_label["Away"]["detail"] == "no socket at this path"
        run("hosts", "check", "missing", fail=True)
        run("hosts", "edit", "shared", "--label", "Mine")
        assert [h["label"] for h in rows(local)] == ["Mine"]
        assert set(directory()[1]) == {"Away", "Desk", "Mine", "SHARED"}
        alias.unlink()
        run("home", fail=True)
        run("hosts", "add", "Held", local.address)
        run("hosts", "edit", "Desk", "--label", "Renamed")
        run("hosts", "remove", "Away")
        snapshot, offline = directory()
        assert not snapshot["home"]["reached"] and snapshot["home"]["copy_time"]
        assert set(offline) == {"Held", "Renamed", "Mine", "SHARED"}, snapshot
        assert offline["Held"]["held"] and not offline["Renamed"]["held"], snapshot
        assert offline["Renamed"]["host"]["updated_at"] == hosts["Desk"]["host"]["updated_at"]
        assert not offline["SHARED"]["held"]
        assert {h["label"] for h in rows(remote)} == {"Away", "Desk", "SHARED"}
        if client == SAURUS:
            alias.symlink_to(local.home / "server.sock")
            run("hosts", "list", fail=True)
            assert [h["label"] for h in rows(local)] == ["Mine"]
            alias.unlink()
            # Simulate a put reaching its server, then losing the acknowledgement.
            remote("api", "call", "hosts.put", json.dumps({"host": offline["Held"]["host"]}))
        alias.symlink_to(remote.home / "server.sock")
        online, synced = directory()
        assert online["home"]["reached"] and set(synced) == set(offline)
        assert all(not v["held"] for v in synced.values())
        assert synced["Held"]["host"]["id"] == offline["Held"]["host"]["id"]
        assert synced["Renamed"]["host"]["id"] == hosts["Desk"]["host"]["id"]
        assert {h["label"] for h in rows(remote)} == {"Held", "Renamed", "SHARED"}
        assert directory()[1] == synced
        if client == SAURUS:
            status = get("-S", "renamed", "server", "status")
            assert status["instance_id"] == json.loads(local("api", "call", "server.status", "{}"))["instance_id"]
            run("hosts", "add", "Fallback", away, local.address)
            first = get("hosts", "check", "fallback")["hosts"][0]
            assert len(first["attempts"]) == 2 and first["endpoint"] == local.address
            assert len(get("hosts", "check", "fallback")["hosts"][0]["attempts"]) == 1
            alias.unlink()
            run("hosts", "edit", "Held", "--label", "Offline edit")
            changed = dict(synced["Held"]["host"], label="Remote edit")
            remote("api", "call", "hosts.put", json.dumps({"host": changed}))
            alias.symlink_to(remote.home / "server.sock")
            report, pending = directory()
            assert report["warnings"] and "Offline edit" in pending
            assert "Remote edit" in {h["label"] for h in rows(remote)}
        run("home", "unset")
        assert get("home")["home"]["this_machine"]
        assert list(directory()[1]) == ["Mine"]
        print(Path(client).name, "→", Path(server).name,
              "literal socket paths, home selection, host checks, local precedence, offline edits and replay passed.")


if __name__ == "__main__":
    for cli in (REX, SAURUS):
        for daemon in (REX, SAURUS):
            scenario(cli, daemon)

