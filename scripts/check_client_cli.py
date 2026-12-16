"""Compare the two client directories and action inspections on private sockets."""
import json
from pathlib import Path
import re
import subprocess

from compare import REX, SAURUS, endpoint
from reverse import bridge


def check(executable):
    with endpoint(executable) as lab:
        flags = ["-S", lab.address, "--autostart=false"]

        def run(cli, *args, status=0):
            process = subprocess.run([cli, *flags, "client", *args], cwd=lab.home, env=lab.env,
                                     text=True, capture_output=True, timeout=8)
            assert process.returncode == status, (args, process.returncode, process.stderr[:500])
            return process.stderr if status else process.stdout

        def compare(*args, status=0):
            def result(cli):
                text = run(cli, *args, status=status)
                if "--json" in args and not status:
                    return json.loads(text)
                return re.sub(r"\b\d+s ago\b", "0s ago", text)
            expected, actual = result(REX), result(SAURUS)
            assert expected == actual, (args, str(expected)[:700], str(actual)[:700])
            return actual

        compare("ls")
        compare("inspect", status=3)
        compare("ls", "-s", "missing", status=3)
        run(SAURUS, "ls", "-q", "--json", status=2)
        run(SAURUS, "ls", "extra", status=2)

        for label in ("Studio", "Build"):
            lab("new", label, "--shell=none", "--", "/bin/cat")
        command = [SAURUS, *flags]
        with bridge(command, lab.env) as (send, wait):
            compare("inspect")
            actions = [
                {"name": "client.check", "title": "Check files", "args": {
                    "type": "object", "properties": {"file": {"type": "string"}, "force": {"type": "boolean"}},
                    "required": ["file"]}},
                {"name": "client.show"},
            ]
            send("saurus.subscribe", label="Work 💻", actions=actions)
            wait(lambda item: item.get("type") == "state")
            client, = send("client.list", kinds=["app"])["clients"]
            key = client["client_id"]
            compare("ls")
            compare("list", "--short=false")
            assert compare("ls", "-s", "Studio", "-q") == key + "\n"
            compare("ls", "--session", "Build", "--json")
            compare("ls", "-s", "Studio", "--all")
            compare("inspect", "-C", "Work 💻")
            compare("inspect", key[-4:])
            compare("inspect", key, "--json")
            compare("inspect", "missing", status=3)
            for cli in (REX, SAURUS):
                table = run(cli, "ls", "--all")
                assert "(you)" in table and "cli" in table and key[-6:] in table, table
                ids = run(cli, "ls", "--all", "--quiet").splitlines()
                assert len(ids) == 2 and key in ids and all(i.startswith("client:") for i in ids)
                rows = json.loads(run(cli, "ls", "--json"))["clients"]
                assert sorted(c["info"]["kind"] for c in rows) == ["app", "cli"]
            with bridge(command, lab.env) as (other, _):
                other("client.set_label", label="Work 💻")
                compare("ls")
                compare("inspect", status=3)
                compare("inspect", "Work 💻", status=3)
                compare("inspect", key[-6:])

        # An ungraceful desktop disconnect stays inspectable for a minute.
        row, = [r for r in json.loads(lab("client", "ls", "--json"))["clients"] if r["client_id"] == key]
        assert row["connection_state"] == "lost"
        assert "(connection lost)" in compare("ls")
        compare("inspect", key)
        print(f"Client lists, filters, actions, ambiguity and lost connections matched on {Path(executable).name}.")


if __name__ == "__main__":
    for server in (REX, SAURUS):
        check(server)
