"""Compare action discovery and send typed commands to isolated Mac workspaces."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from check_input import COLLECT
from compare import REX, ROOT, SAURUS, endpoint


def signature(row):
    def structure(value):
        if isinstance(value, dict):
            return {k: structure(v) for k, v in value.items() if k != "description"}
        if isinstance(value, list):
            return [structure(v) for v in value]
        return value
    return (row["kind"], row["category"], row.get("repeats", False), structure(row.get("args")))


def catalog(rows):
    index = {row["name"]: signature(row) for row in rows}
    assert len(rows) == len(index)
    return index


# Saurus always uses its bundled icon. Check the absence of the artwork
# picker independently, then compare every other reference action in order.
ICON_PICKER = "client.setting.interface.app_icon.selection"


def shared_actions(reference):
    return [row for row in reference if row["name"] != ICON_PICKER]


def compare(expected, current):
    assert ICON_PICKER not in current
    missing = sorted(expected.keys() - current.keys())
    different = sorted(k for k in expected.keys() & current.keys() if expected[k] != current[k])
    assert not missing and not different, (missing, different)


def exercise(server, reference):
    with endpoint(server) as lab:
        output = lab.home / "received"
        lab("new", "actions", "--shell=none", "--", sys.executable, "-c", COLLECT, str(output), "plain")
        env = dict(lab.env, SAURUS_ACTION_LAB=str(lab.home), SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        if server == REX:
            env["SAURUS_ACTION_ENDPOINT"] = lab.address
        mac = subprocess.Popen(
            ["swift", "test", "--skip-build", "--filter", "desktopClientActions"],
            env=env, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )

        def wait_for(predicate):
            for _ in range(600):
                if predicate():
                    return
                if mac.poll() is not None:
                    raise RuntimeError(mac.communicate()[0][-1500:])
                time.sleep(.05)
            raise TimeoutError("waiting for desktop or PTY")

        def call(cli, *args):
            result = subprocess.run(
                [cli, "-S", lab.address, "--autostart=false", "-C", "ActionFixture", *args],
                env=lab.env, cwd=lab.home, capture_output=True, text=True, timeout=10,
            )
            assert not result.returncode, (args, result)
            return result.stdout

        try:
            wait_for(lambda: (lab.home / "ready").exists() and output.exists())
            expected = b""
            seen = None
            for cli in (SAURUS, REX):
                rows = json.loads(call(cli, "actions", "--json"))["actions"]
                actual = catalog(rows)
                if reference:
                    compare(reference, actual)
                if seen is not None:
                    assert seen == actual
                seen = actual
                assert actual["client.key.forward"] == ("client", "Pane", True, None)
                assert actual["pane.send_key"][3]["properties"]["key"]["type"] == "string"
                assert actual["client.tab.goto"][3]["properties"]["index"]["type"] == "integer"
                for key in ("7", "ctrl+u", "enter"):
                    call(cli, "do", "pane.send_key", "key=" + key)
                expected += b"7\x15\r"
                wait_for(lambda: len(output.read_bytes()) >= len(expected))
                assert output.read_bytes() == expected
                call(cli, "do", "client.tab.mute", "muted=false")
                call(cli, "do", "client.tab.goto", "index=1")
                print(f"{Path(cli).name} → Mac on {Path(server).name} discovered {len(actual)} actions "
                      "and delivered string, number and boolean arguments.", flush=True)

            target, = [client["client_id"] for client in json.loads(lab("client", "ls", "--json"))["clients"]
                       if client.get("info", {}).get("label") == "ActionFixture"]
            for name, args in [
                ("client.key.forward", {}), ("pane.send_key", {"key": 7}),
                ("client.tab.goto", {"index": True}), ("client.tab.mute", {"muted": 0}),
                ("pane.focus", {"direction": "up", "wrap": "no"}),
                ("pane.resize", {"direction": "left", "amount": -3}),
                ("client.setting.interface.tabs.count", {"increase": 1.5}),
            ]:
                payload = dict(client_id=target, action=name, args=args)
                try:
                    lab("api", "call", "client.perform", json.dumps(payload))
                except ValueError as exc:
                    if name == "client.key.forward":
                        assert "code=not_supported" in str(exc) and "Send Key to Server" in str(exc), exc
                    else:
                        assert f'arguments for "{name}":' in str(exc), (name, exc)
                        assert "code=bad_request" in str(exc), (name, exc)
                else:
                    raise AssertionError(f"accepted invalid action {name}")
            assert output.read_bytes() == expected
            print("Rejected seven invalid direct requests without extra input.", flush=True)
        finally:
            (lab.home / "finish").touch()
            try:
                text = mac.communicate(timeout=10)[0]
            except subprocess.TimeoutExpired:
                mac.kill()
                mac.wait()
                raise
        assert mac.returncode == 0 and "desktopClientActions() passed" in text, text[-1400:]
        return seen


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference-client", help="read only the action list of this local Rex client ID")
    args = parser.parse_args()
    baseline = None
    if args.reference_client:
        raw = subprocess.check_output(
            [REX, "--autostart=false", "-C", args.reference_client, "actions", "--json"], timeout=8)
        baseline = catalog(shared_actions(v for v in json.loads(raw)["actions"] if v["kind"] == "client"))
        assert "client.key.forward" in baseline
    local = exercise(SAURUS, baseline)
    remote = exercise(REX, baseline)
    assert local == remote
    if baseline:
        print(f"Matched {len(baseline)} live Rex IDs, categories, argument schemas and repeat flags.")

