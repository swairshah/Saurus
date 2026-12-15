#!/usr/bin/env python3
"""Cross-test a standalone executable plugin in disposable profiles and Unix sockets."""

from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from compare import REX, SAURUS, ROOT

CREATOR = "org.example.counter"
FLAVOR = CREATOR + ".default"


@contextmanager
def running(server, root, *flags):
    sock = root / "control.sock"
    address = "unix://" + str(sock)
    init = root / "init.lua"
    init.touch()
    env = dict(
        HOME=str(root),
        TMPDIR=str(root),
        PATH="/usr/bin:/bin",
        SHELL="/bin/sh",
        XDG_CONFIG_HOME=str(root),
        XDG_RUNTIME_DIR=str(root),
        XDG_STATE_HOME=str(root),
        XDG_DATA_HOME=str(root),
        SAURUS_CONFIG=str(init),
        SAURUS_HOME=str(root / "state"),
        SAURUS_SOCKET=str(sock),
        REX_CONFIG=str(init),
    )
    if "GORACE" in os.environ:
        env["GORACE"] = os.environ["GORACE"]
    command = [
        server,
        "server",
        "run",
        "--listen",
        address,
        "--state-dir",
        str(root / "state"),
        "--config",
        str(init),
        *flags,
    ]
    log = root / "server.log"
    with log.open("ab") as stream:
        proc = subprocess.Popen(
            command, cwd=root, env=env, stdout=stream, stderr=stream
        )

    def cli(*args, exe=SAURUS, ok=True):
        p = subprocess.run(
            [
                exe,
                *([] if args[0] == "config" else ["-S", address, "--autostart=false"]),
                *args,
            ],
            env=env,
            cwd=root,
            capture_output=True,
            text=True,
            timeout=10,
        )
        assert (p.returncode == 0) == ok, (args, p.stdout, p.stderr)
        return p.stdout if ok else p.stderr

    def api(method, **params):
        return json.loads(
            cli("api", "call", method, json.dumps(params)).strip() or "{}"
        )

    api.cli = cli
    api.env = env
    try:
        for _ in range(200):
            if sock.exists() or proc.poll() is not None:
                break
            time.sleep(0.02)
        assert proc.poll() is None and sock.exists(), log.read_text()[-800:]
        assert api("server.status")["pid"] == proc.pid
        yield api
    finally:
        if proc.poll() is None:
            proc.terminate()
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise
        assert proc.returncode == 0, (server, proc.returncode, log.read_text()[-900:])


def stats(api, target):
    return api(CREATOR + ".stats", **target)


def eventually(api, target, old, value):
    for _ in range(60):
        try:
            current = stats(api, target)
        except AssertionError:
            time.sleep(0.08)
            continue
        if current["instance"] != old:
            assert current["number"] == value, current
            return current["instance"]
        time.sleep(0.08)
    raise AssertionError("plugin instance did not change")


def exercise(binary, server, clients):
    with tempfile.TemporaryDirectory(prefix="sb.", dir="/tmp") as tmp:
        base = Path(tmp)
        directory = base / "plugins"
        directory.mkdir()
        shutil.copy2(binary, directory / "counter")
        (directory / "readme").write_text("Not executable")
        other = base / "empty"
        other.mkdir()
        flags = ["--block-dir", str(directory), "--block-dir", str(other)]
        with running(server, base, *flags) as api:
            listing = api("block_creator.list")["creators"]
            (creator,) = (c for c in listing if c["name"] == CREATOR)
            assert creator.pop("host_id") == api("server.status")["host_id"]
            methods = creator["api"]["methods"]
            assert set(methods) == {"add", "stats", "value"}
            assert (
                creator["api"]["events"]["changed"]["payload_schema"]["type"]
                == "object"
            )
            (custom,) = (
                x for x in api("help.all")["block_types"] if x["creator"] == CREATOR
            )
            assert {x["invoke"]["method"] for x in custom["methods"]} == {
                CREATOR + "." + k for k in methods
            }
            session = json.loads(
                api.cli("new", "test", "--shell=none", "--json", "--", "/bin/cat")
            )
            sid = session["session_id"]
            spec = dict(flavor=FLAVOR, label="Counter", options={"begin": 3})
            detached = api("session.new_block", session_id=sid, **spec)
            target = dict(session_id=sid, block_id=detached["block_id"])
            assert (
                api("session.describe_block", **target)["block"]["placement"]
                == "detached"
            )
            placed = api("session.new_window", session_id=sid, layout={"block": spec})
            pane = dict(session_id=sid, block_id=placed["block_ids"][0])
            detail = api("session.describe_block", **pane)
            assert (
                detail["block"]["placement"] == "placed"
                and detail["api"] == creator["api"]
            )
            number = 3
            for client in clients:

                def cli(*a):
                    return api.cli(*a, exe=client)

                result = json.loads(
                    cli("block", "call", "add", '{"amount":4}', "-b", pane["block_id"])
                )
                number += 4
                assert result["number"] == number, result
                result = json.loads(
                    cli(
                        "api",
                        "call",
                        CREATOR + ".add",
                        json.dumps(dict(pane, args={"amount": -1})),
                    )
                )
                number -= 1
                assert result == {"number": number}, result
                assert json.loads(
                    cli("block", "call", "value", "-b", target["block_id"])
                ) == {"number": 3}
                script = (
                    'local ev=assert(rex.wait("org.example.counter.changed",{},3));'
                    "print(rex.json.encode(ev));rex.stop(0)"
                )
                with ThreadPoolExecutor(max_workers=1) as pool:
                    watcher = pool.submit(cli, "do", "-s", sid, "-e", script)
                    time.sleep(0.35)
                    api(CREATOR + ".add", **pane, args={"amount": 1})
                    number += 1
                    event = json.loads(watcher.result())
                assert event == dict(
                    pane,
                    type="block_event",
                    source="session",
                    creator_name=CREATOR,
                    name="changed",
                    number=number,
                    payload={"number": number},
                ), event
                print(
                    f"{Path(client).name} on {Path(server).name} called both plugin blocks and received a Lua event."
                )
            first = stats(api, pane)
            assert first["events"] >= 2
            api(
                "block.event",
                **pane,
                event={"type": "focus", "payload": {"action": "in"}},
            )
            assert stats(api, pane)["events"] > first["events"]
            assert (
                "method"
                in api.cli(
                    "api", "call", CREATOR + ".absent", json.dumps(pane), ok=False
                ).lower()
            )
            api("block.close", **target)
            if server == SAURUS:
                script = (
                    'local b = assert(rex.block("'
                    + pane["block_id"]
                    + '"));print(assert(b:add({amount=2})).number)'
                )
                number += 2
                assert int(api.cli("do", "-s", sid, "-e", script).strip()) == number

                # A request can fail during a handoff. Every acknowledged
                # mutation must appear exactly once in the replacement process.
                def add(_):
                    try:
                        return api(CREATOR + ".add", **pane)["number"]
                    except AssertionError as exc:
                        if "offline" not in str(exc):
                            raise
                        return None

                with ThreadPoolExecutor(max_workers=5) as pool:
                    updates = [pool.submit(add, i) for i in range(16)]
                    api("server.plugin_restart", name="counter")
                    successes = [f.result() for f in updates if f.result() is not None]
                assert sorted(successes) == list(
                    range(number + 1, number + 1 + len(successes))
                )
                number += len(successes)
                eventually(api, pane, first["instance"], number)
                print("All acknowledged mutations survived concurrent restart.")
            time.sleep(0.35)
        with running(server, base, *flags) as api:
            after = stats(api, pane)
            assert (
                after["instance"] != first["instance"] and after["number"] == number
            ), after
            assert all(
                b["block_id"] != target["block_id"]
                for b in api("session.list_blocks", session_id=sid)["blocks"]
            )
            api("session.destroy", session_id=sid)
            print(
                f"{Path(server).name} restored the same counter ID and value after shutdown."
            )
        return creator


def desktop(binary, server):
    with tempfile.TemporaryDirectory(prefix="sd.", dir="/tmp") as tmp:
        base = Path(tmp)
        directory = base / "plugins"
        directory.mkdir()
        shutil.copy2(binary, directory / "counter")
        with running(server, base, "--block-dir", str(directory)) as api:
            api.cli("new", "desk", "--shell=none", "--", "/bin/cat")
            env = {
                k: v
                for k, v in os.environ.items()
                if not k.startswith(("SAURUS_", "REX_", "XDG_"))
            }
            env.update(api.env)
            env.update(
                SAURUS_DESKTOP_PLUGIN_LAB="1",
                SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
            )
            env["PATH"] = os.environ["PATH"]
            result = subprocess.run(
                ["swift", "test", "--skip-build", "--filter", "desktopPluginLifecycle"],
                cwd=ROOT,
                env=env,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                timeout=60,
            )
            assert (
                result.returncode == 0
                and "desktopPluginLifecycle() passed" in result.stdout
            ), result.stdout[-2000:]
            print(
                f"The Mac picker opened a counter tab, added 7 to 35 and closed it on {Path(server).name}."
            )


def supervision(binary):
    with tempfile.TemporaryDirectory(prefix="sp.", dir="/tmp") as tmp:
        base = Path(tmp)
        wrapper = base / "supervised"
        wrapper.write_text(f"""#!{sys.executable}
import subprocess, os, json, sys, time
from pathlib import Path
assert sys.argv[1:] == ['private_arg']
assert os.getenv("VARIABLE") == "private_env"
assert json.loads(os.environ["REX_BLOCKSERVER_SETTINGS"])["tag"] in ("private_setting","new")
fd = int(os.environ["REX_BLOCKSERVER_INFO_FD"])
child = subprocess.Popen([{str(binary)!r}],pass_fds=(fd,))
os.close(fd)
while child.poll() is None:
    if Path("exit-request").exists():
        Path("exit-request").unlink()
        child.terminate()
        child.wait(timeout=3)
    time.sleep(.01)
""")
        wrapper.chmod(0o700)
        init = base / "init.lua"
        config = """rex.plugin{name="demo",program="./supervised",args={"private_arg"},
          env={VARIABLE="private_env"},settings={tag="private_setting"}}"""
        init.write_text(config)
        with running(SAURUS, base, "--block-plugin-reload") as api:
            checked = api.cli("config", "check", str(init), "--json")
            assert (
                "private_" not in checked
                and json.loads(checked)["plugins"][0]["name"] == "demo"
            )
            s = api(
                "session.create",
                label="test",
                initial_windows=[{"layout": {"block": {"flavor": FLAVOR}}}],
            )
            target = dict(
                session_id=s["session_id"],
                block_id=s["initial_windows"][0]["block_ids"][0],
            )
            assert api(CREATOR + ".add", **target, args={"amount": 8})["number"] == 8
            original = stats(api, target)["instance"]
            api("server.config_reload")
            assert stats(api, target)["instance"] == original
            init.write_text('rex.plugin{name="demo",args={false}}')
            api.cli("api", "call", "server.config_reload", "{}", ok=False)
            assert stats(api, target)["instance"] == original
            init.write_text(config.replace("private_setting", "new"))
            api("server.config_reload")
            original = eventually(api, target, original, 8)
            wrapper.touch()
            original = eventually(api, target, original, 8)
            time.sleep(0.35)
            (base / "exit-request").touch()
            original = eventually(api, target, original, 8)
            init.write_text('rex.plugin{name="demo",disabled=true}')
            api("server.config_reload")
            assert all(
                c["name"] != CREATOR for c in api("block_creator.list")["creators"]
            )
            assert (
                api("session.describe_block", **target)["block"]["creator_name"]
                == CREATOR
            )
            init.write_text(config)
            api("server.config_reload")
            eventually(api, target, original, 8)
            api("session.destroy", session_id=target["session_id"])
            print(
                "Lua redaction, failed reload, settings change, file watch, crash recovery and disable/enable passed."
            )


if __name__ == "__main__":
    clients = [SAURUS] + ([REX] if Path(REX).is_file() else [])
    with tempfile.TemporaryDirectory(prefix="saurus-plugin.") as tmp:
        binary = Path(tmp) / "counter"
        subprocess.run(
            ["go", "build", "-o", binary, "../examples/counter.go"],
            check=True,
            cwd=ROOT / "server",
        )
        rows = [exercise(binary, server, clients) for server in clients]
        assert all(row == rows[0] for row in rows), rows
        supervision(binary)
        if os.getenv("SAURUS_TEST_DESKTOP_PLUGINS") == "1":
            for server in clients:
                desktop(binary, server)
