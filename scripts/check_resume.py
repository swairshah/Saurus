"""Exercise scoped resume rules in disposable terminal servers and home directories."""

import json
import os
import shutil
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory

from compare import REX, ROOT, SAURUS
from reverse import bridge

CONFIG = """
rex.set("resume.trust.report", {
 command={"writer", "--resume", rex.match.id},
 dir=BOX, env={LAB_COLOR="keep"},
 flags={["--model"]={"keep",values=1}, ["--once"]="drop", ["--verbose"]="keep"},
 except={"run","serve"}
})
rex.set("resume.trust.reader", {
 command={"viewer",rex.match.name},dir=BOX, detect=true,
 flags={["--model"]={"keep",values=1}, ["--once"]="drop", ["--verbose"]="keep"}
})
"""


@contextmanager
def server(exe, home, *, profile=None, client=REX):
    address = "unix://" + str(home / "server.sock")
    conf = home / "init.lua"
    env = {
        k: v
        for k, v in (os.environ if profile is None else profile).items()
        if not k.startswith(("SAURUS_", "REX_", "LAB_", "XDG_", "OSC7577"))
    }
    env.update(
        HOME=str(home),
        SHELL="/bin/zsh",
        ZDOTDIR=str(home),
        PATH=f"{home}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        REX_CONFIG=str(conf),
        SAURUS_CONFIG=str(conf),
        SAURUS_HOME=str(home),
        SAURUS_SOCKET=str(home / "server.sock"),
    )

    def lab(*args):
        p = subprocess.run(
            [client, "-S", address, "--autostart=false", "--timeout=3s", *args],
            cwd=home,
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
        )
        if p.returncode:
            raise RuntimeError(p.stderr[:500])
        return p.stdout

    with (home / "server.log").open("ab") as log:
        proc = subprocess.Popen(
            [
                exe,
                "server",
                "run",
                "--listen",
                address,
                "--config",
                str(conf),
                "--state-dir",
                str(home / "state"),
            ],
            env=env,
            cwd=home,
            stdout=log,
            stderr=log,
        )
    try:
        for _ in range(120):
            if proc.poll() is not None:
                raise RuntimeError((home / "server.log").read_text()[-500:])
            try:
                if (home / "server.sock").is_socket():
                    lab("ls", "--json")
                    break
            except RuntimeError:
                pass
            time.sleep(0.04)
        else:
            raise TimeoutError("waiting for test server")
        lab.env, lab.address = env, address
        yield lab
    finally:
        proc.terminate()
        proc.wait(timeout=10)


def logs(home, name):
    f = home / (name + ".jsonl")
    return (
        [json.loads(line) for line in f.read_text().splitlines()] if f.exists() else []
    )


def setup(home, program):
    (home / "bin").mkdir()
    for name in ("writer", "viewer"):
        shutil.copy2(program, home / "bin" / name)
    (home / "init.lua").write_text(
        "local BOX = " + json.dumps(str(home.resolve())) + "\n" + CONFIG
    )
    (home / ".zshrc").write_text('export PATH="' + str(home) + '/bin:$PATH"\n')
    (home / ".zprofile").write_text((home / ".zshrc").read_text())


def start(lab, home, name):
    args = ["--model", "two words $(touch should-not-exist)", "--once", "--verbose"]
    if name == "writer":
        args += ["sample prompt"]
    else:
        args.insert(2, "project/one")
    lab(
        "new",
        name,
        "--cwd",
        str(home),
        "--shell=none",
        "--",
        "/usr/bin/env",
        "LAB_COLOR=blue",
        "LAB_TEMP=transient",
        str(home / "bin" / name),
        *args,
    )
    return json.loads(lab("block", "ls", "-s", name, "--json"))["blocks"][0]["block_id"]


def record(lab, bid):
    return json.loads(lab("block", "call", "program_resume_records", "-b", bid))[
        "records"
    ]


def wait_for(description, check, timeout=7):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.06)
    raise AssertionError("timeout: " + description)


def normalized(lab, home, name, bid):
    def get():
        rows = record(lab, bid)
        return rows[0] if rows and rows[0].get("trusted") else None

    row = wait_for("trusted " + name, get)
    assert row["cwd"] == str(home), row
    assert row["program_path"] == str(home / "bin" / name), row
    assert row["owner"].pop("pid") == logs(home, name)[-1]["pid"], row
    for k in ("reported_at", "cwd", "program_path"):
        del row[k]
    return row


def inspect_rules(exe, path, as_json=True):
    args = [exe, "config", "check", str(path)]
    if as_json:
        args.append("--json")
    result = subprocess.check_output(
        args,
        cwd=path.parent,
        env=dict(HOME=str(path.parent), PATH="/usr/bin:/bin"),
        text=True,
    )
    return json.loads(result) if as_json else result


def compare_config():
    samples = [
        "",
        CONFIG.replace("dir=BOX", "dir='~/code'"),
        'rex.set("resume.defaults",false)\nrex.set("resume.trust.monitor",{command={"htop"}, detect=true})',
        'rex.set("resume.trust.claude.flags.--model","drop")\n'
        'rex.set("resume.trust.claude.flags.--no-chrome",false)\n'
        'rex.set("resume.trust.crush.except","help")\n'
        'rex.set("resume.trust.codex",false)\n',
        'rex.set("resume.trust.app",{command={{"doc","editor"},{"open","-o"},rex.match.id{prefix="A-"},rex.match.under("~/docs")},flags={["--theme"]={action="keep",values=1}},dir={"~/work","/srv"}})\n'
        'rex.set("resume.trust.app.flags.--theme","drop")\n',
        'rex.set("resume.trust.codex.dir","~/old")\n'
        'rex.set("resume.trust.codex",{command={"review",rex.match.name},flags={},env={LAB_COLOR="keep"}})\n'
        'rex.set("resume.trust.codex.dir","~/new")\n',
    ]
    with TemporaryDirectory(dir="/tmp") as tmp:
        path = Path(tmp) / "init.lua"
        for i, src in enumerate(samples):
            path.write_text(src)
            for machine in (True, False):
                original = inspect_rules(REX, path, machine)
                ours = inspect_rules(SAURUS, path, machine)
                if machine:
                    for key in original.keys() | ours.keys():
                        assert original.get(key) == ours.get(key), (
                            i,
                            key,
                            str(ours.get(key))[:240],
                        )
                else:
                    if original != ours:
                        import difflib

                        raise AssertionError(
                            (
                                i,
                                list(
                                    difflib.unified_diff(
                                        original.splitlines(), ours.splitlines()
                                    )
                                )[:20],
                            )
                        )
    print(
        f"Matched {len(samples)} Lua reports from both config check and config check --json."
    )


def resume_events(exe, worker):
    """Compare public event frames with the private, on-demand records."""
    with TemporaryDirectory(dir="/tmp") as tmp:
        home = Path(tmp).resolve()
        setup(home, worker)
        with server(exe, home) as lab, bridge(
            [SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True
        ) as (send, until):
            send("session.attach_all", event_scope="all")

            def change(bid, reason, expected):
                def matches(msg):
                    event = msg.get("payload", {}).get("payload", {}).get("event", {})
                    data = event.get("payload", {})
                    return (event.get("type") == "block_event" and data.get("block_id") == bid
                            and data.get("name") == "program_resume_changed")

                packet = until(matches)["payload"]["payload"]["event"]["payload"]
                assert packet["creator_name"] == "com.superlogical.terminal"
                data = packet["payload"]
                assert set(data) == {"records", "reason"} and data["reason"] == reason, data
                if expected is None:
                    assert data["records"] == []
                    return
                row, = data["records"]
                assert row == expected, (row, expected)

            def description(bid, name):
                row = record(lab, bid)[0]
                assert row["program"] == name and row["command"]
                if name == "writer":
                    assert row["env"] == ["LAB_COLOR=blue"] and row["reported_command"]
                return {k: row[k] for k in ("owner", "program", "cwd", "reported_at", "source",
                                            "chosen", "trusted", "rule") if k in row}

            shell = json.loads(lab(
                "new", "parent", "--cwd", str(home), "--json", "--shell=none", "--",
                "/bin/zsh", "-f", "-i"))
            parent = shell["initial_windows"][0]["block_ids"][0]
            for name, args, why in (("writer", "--model private-option", "report"),
                                    ("viewer", "project", "detected")):
                lab("send", "-b", parent, "--submit",
                    f"LAB_REPORT_CONTROL=1 LAB_COLOR=blue ./bin/{name} {args}")
                wait_for("relative shell launch", lambda: record(lab, parent))
                row = description(parent, name)
                assert row["trusted"] and row["chosen"]
                change(parent, why, row)
                lab("send-key", "-b", parent, "ctrl+c")
                change(parent, "owner_exited", None)
                assert not record(lab, parent)
                assert json.loads(lab("block", "call", "process", "-b", parent))["foreground"]["name"] == "zsh"

            created = json.loads(lab(
                "new", "writer", "--cwd", str(home), "--json", "--shell=none", "--",
                "/usr/bin/env", "LAB_REPORT_CONTROL=1", "LAB_COLOR=blue", str(home / "bin/writer"),
                "--model", "private-option", "sample prompt"))
            writer = created["initial_windows"][0]["block_ids"][0]
            owner = {"session_id": created["session_id"], "block_id": writer}

            def send_line(command):
                send("block.method", **owner, method="write", args={"data": command + "\r"})

            for cmd, why in [("", None), ("clear", "clear"), ("reject", "rejected")]:
                if cmd:
                    send_line(cmd)
                    change(writer, why, None)
                    assert not record(lab, writer)
                    send_line("report")
                wait_for("resume report", lambda: record(lab, writer))
                reported = description(writer, "writer")
                change(writer, "report", reported)
            viewer = start(lab, home, "viewer")
            wait_for("detected", lambda: record(lab, viewer))
            detected = description(viewer, "viewer")
            change(viewer, "detected", detected)
            (home / "init.lua").write_text("-- remove both rules\n")
            assert not json.loads(lab("config", "reload", "--json"))["diagnostics"]
            for bid, row in [(writer, reported), (viewer, detected)]:
                del row["trusted"], row["rule"]
                if bid == viewer:
                    del row["chosen"]
                row["untrusted_reason"] = "no_rule"
                change(bid, "rules_changed", row)
            assert record(lab, writer)[0]["untrusted_reason"] == "no_rule"
            assert record(lab, viewer) == []
            print(Path(exe).name, "passed public resume records, clears, rejection, detection and rule removal.")


def exercise(exe, worker):
    with TemporaryDirectory(dir="/tmp") as tmp:
        home = Path(tmp).resolve()
        setup(home, worker)
        names = ("writer", "viewer")
        with server(exe, home) as lab:
            ids = {name: start(lab, home, name) for name in names}
            # Process detection can precede the worker's first write. Wait for
            # the PID evidence just as we do on each subsequent restart.
            for name in names:
                wait_for(name + " first start", lambda: logs(home, name))
            before = [normalized(lab, home, n, ids[n]) for n in names]
            time.sleep(1.7)
        if exe == SAURUS:
            saved = (home / "state/state.json").read_bytes()
            assert all(
                word not in saved
                for word in (b"sample prompt", b"--once", b"LAB_TEMP", b"OSC7577_TOKEN")
            )
        for cycle in [2, 3]:
            with server(exe, home) as lab:
                for n in names:
                    wait_for(
                        n + " restart " + str(cycle),
                        lambda: len(logs(home, n)) >= cycle,
                    )
                after = [normalized(lab, home, n, ids[n]) for n in names]
                assert before == after, (before, after)
                for name, row in zip(names, after):
                    entries = logs(home, name)
                    assert (
                        len(entries) == cycle
                        and len(set(e["pid"] for e in entries)) == cycle
                    )
                    entry = entries[-1]
                    assert (
                        entry["color"] == ("blue" if name == "writer" else "")
                        and not entry["temp"]
                    ), entry
                    assert entry["argv"] == row["command"] and entry["cwd"] == str(
                        home
                    ), entry
                    proc = json.loads(lab("block", "call", "process", "-b", ids[name]))
                    assert (
                        proc["child"]["name"] == "zsh"
                        and proc["foreground"]["name"] == name
                    ), proc
                time.sleep(1.7)
                if cycle == 3:
                    # The recovered shell must not keep the program's variables.
                    name = "writer"
                    lab("send-key", "-b", ids[name], "ctrl+c")

                    def shell():
                        p = json.loads(lab("block", "call", "process", "-b", ids[name]))
                        return p.get("foreground", {}).get("name") == "zsh"

                    wait_for("shell after exit", shell)
                    output = home / (name + ".shell")
                    lab(
                        "send",
                        "-b",
                        ids[name],
                        "--submit",
                        '(pwd; echo "color=$LAB_COLOR temp=$LAB_TEMP") > '
                        + output.name,
                    )
                    wait_for(
                        "shell command",
                        lambda: output.exists()
                        and len(output.read_text().splitlines()) == 2,
                    )
                    cwd, status = output.read_text().splitlines()
                    assert Path(cwd).resolve() == home and status == "color= temp=", (
                        status
                    )
                    assert not (home / "should-not-exist").exists()
        (home / "init.lua").write_text('rex.set("resume.defaults",false)\n')
        with server(exe, home) as lab:
            for name in names:
                proc = json.loads(lab("block", "call", "process", "-b", ids[name]))
                assert proc["foreground"]["name"] in ("login", "zsh"), proc
                assert not record(lab, ids[name])
            assert [len(logs(home, n)) for n in names] == [3, 3]
        print(
            Path(exe).name,
            "resumed a reported and a detected program twice, returned to the shell and respected rule removal.",
        )
        return before


if __name__ == "__main__":
    compare_config()
    with TemporaryDirectory(dir="/tmp") as tmp:
        worker = Path(tmp) / "worker"
        subprocess.run(
            ["go", "build", "-o", worker, ROOT / "scripts/fixtures/resume.go"],
            check=True,
            cwd=ROOT,
        )
        for exe in (REX, SAURUS):
            resume_events(exe, worker)
        assert exercise(REX, worker) == exercise(SAURUS, worker)
