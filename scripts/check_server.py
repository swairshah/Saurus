#!/usr/bin/env python3
"""Verify a disposable detached server. Never connect to the user's socket."""

import json
import os
from pathlib import Path
import signal
import select
import subprocess
import tempfile
import time

from reverse import bridge

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("SAURUS_CLI", ROOT / "dist/saurus")).resolve()


def run():
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="saurus-detached.") as home:
        folder = Path(home)
        state = folder / "state"
        address = state / "server.sock"
        script = folder / "test.lua"
        script.write_text('rex.bind("ctrl+q","pane.zoom")\n')
        env = {k: v for k, v in os.environ.items() if not k.startswith(("SAURUS_", "REX_"))}
        env.update(HOME=home, SAURUS_HOME=str(state), SAURUS_SOCKET=str(address),
                   SAURUS_CONFIG=str(script))
        log = state / "server.log"

        def cli(*args, fails=False):
            result = subprocess.run(
                [CLI, "--autostart=false", *args], env=env, cwd=folder, text=True,
                capture_output=True, timeout=7,
            )
            assert bool(result.returncode) == fails, (args, result.stderr[:240])
            return result

        def lines(*args):
            return cli("server", "logs", *args).stdout.splitlines()

        watcher = None
        try:
            cli("server", "start", "--max-sessions", "-1", fails=True)
            assert not address.exists()
            cli("server", "start", "--websocket-origin-pattern", "*", fails=True)
            assert not address.exists()
            start = cli("server", "start", "--state-dir", "state", "--config", "test.lua",
                        "--env", "SAURUS_EXAMPLE=first", "--max-sessions", "1", "--json",
                        "--restore=false", "--log-format", "json", "--log-max-size", "4KiB",
                        "--websocket-origin-pattern", "https://*.example.org",
                        "--websocket-origin-pattern=http://localhost:3000")
            info = json.loads(start.stdout)
            assert Path(info["endpoint"].removeprefix("unix://")).resolve() == address.resolve()
            assert Path(info["config"]["path"]).resolve() == script.resolve()
            flags = ["https://*.example.org", "http://localhost:3000"]
            selected = "https://app.example.net"
            assert info["websocket_origins"]["active"] == flags
            desktop = [CLI, "-S", "unix://" + str(address), "--autostart=false"]
            with bridge(desktop, env) as (send, _):
                assert send("server.status")["instance_id"] == info["instance_id"]
                result = send("saurus.origins", instance_id=info["instance_id"],
                              operation="add", pattern=selected)
                assert result["restart_required"] and result["configured"] == [selected]
                assert result["active"] == flags
                assert send("saurus.status")["websocket_origins"] == result
            host = json.loads(cli("hosts", "add", "Test", "ssh://one", "ssh://two", "--json").stdout)
            assert json.loads(lines("-n", "1")[0])["msg"] == "server started"
            assert not lines("--lines", "0")
            again = cli("server", "start", "--env", "SAURUS_EXAMPLE=second", "--json")
            assert info["instance_id"] == json.loads(again.stdout)["instance_id"]
            assert "SAURUS_EXAMPLE" in again.stderr and "second" not in again.stderr
            cli("new", "lab", "--shell=none", "--", "/bin/sh", "-c",
                'echo "$SAURUS_EXAMPLE" > "$HOME/received"; exec /bin/cat')
            for _ in range(60):
                if (folder / "received").exists():
                    break
                time.sleep(.03)
            assert (folder / "received").read_text().strip() == "first"
            cli("new", "excess", "--shell=none", "--", "/bin/cat", fails=True)
            cli("server", "stop", "--if-idle", fails=True)
            check = cli("config", "check", "--json")
            assert json.loads(check.stdout)["bindings"] == 1
            current = json.loads(cli("server", "status", "--json").stdout)
            assert current["config"]["generation"] == info["config"]["generation"]
            assert current["pid"] == info["pid"]
            watcher = subprocess.Popen(
                [CLI, "server", "logs", "--all", "--follow"], env=env, cwd=folder,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            assert select.select([watcher.stdout], [], [], 5)[0], "log follower did not start"
            assert json.loads(watcher.stdout.readline())["msg"] == "server started"
            log.rename(log.with_suffix(".old"))
            os.kill(info["pid"], signal.SIGHUP)
            for _ in range(100):
                if log.exists() and log.stat().st_size:
                    break
                time.sleep(.03)
            assert json.loads(lines("--all")[0])["msg"] == "server log reopened"
            cli("server", "stop")
            output, error = watcher.communicate(timeout=6)
            assert not watcher.returncode, error
            assert [json.loads(line)["msg"] for line in output.splitlines()] == [
                "server log reopened", "server stopped",
            ], output
            assert not (state / "state.json").exists()
            cli("server", "logs", "--all")
            assert not address.exists()
            def stop():
                cli("server", "stop")
                for _ in range(100):
                    if not address.exists():
                        return
                    time.sleep(.04)
                raise TimeoutError("test server did not stop")

            fresh = json.loads(cli("server", "start", "--json").stdout)
            assert fresh["websocket_origins"]["active"] == [selected]
            assert fresh["host_id"] == info["host_id"]
            directory = json.loads(cli("hosts", "list", "--json").stdout)
            assert directory["home"]["this_machine"] and directory["home"]["reached"]
            assert directory["hosts"] == [{"host": host["host"], "held": False, "from": "home"}]
            cli("hosts", "remove", "test")
            with bridge(desktop, env) as (send, _):
                origins = send("saurus.origins", instance_id=fresh["instance_id"],
                               operation="remove", pattern=selected)
                assert origins["restart_required"] and not origins["configured"]
                assert origins["active"] == [selected]
            stop()
            final = json.loads(cli("server", "start", "--json").stdout)
            assert final["host_id"] == info["host_id"]
            assert not final["websocket_origins"]["active"]
            assert not json.loads(cli("hosts", "list", "--json").stdout)["hosts"]
            stop()
            print("Detached setup, capacity, idle stop, check isolation, rotation and follow passed.")
            print("Desktop web origin changes passed two restarts, including removal.")
        finally:
            if watcher and watcher.poll() is None:
                watcher.kill()
                watcher.wait()
            if address.is_socket():
                subprocess.run([CLI, "--autostart=false", "server", "stop"], env=env,
                               cwd=folder, timeout=4, capture_output=True)


if __name__ == "__main__":
    run()
