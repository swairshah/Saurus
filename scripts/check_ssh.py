# /// script
# requires-python = ">=3.10"
# dependencies = ["asyncssh==2.24.2"]
# ///
"""Use a private SSH agent and a loopback-only, temporary SSH/SFTP server."""
import asyncio
from contextlib import nullcontext
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time

import asyncssh
from check_agent_forward import shell
from check_forward_targets import exercise as forward_targets
from compare import endpoint, SAURUS, REX, ROOT
from reverse import bridge


def exercise(remote, port, key, known, reference):
    home = remote.home
    bin_dir = home / "bin"
    bin_dir.mkdir()
    for name in ("ssh", "scp"):
        wrapper = bin_dir / name
        wrapper.write_text(f'#!/bin/sh\nexec /usr/bin/{name} -F "$HOME/config" "$@"\n')
        wrapper.chmod(0o700)
    (home / "known").write_bytes(f"[127.0.0.1]:{port} ".encode() + known)
    (home / "config").write_text(
        "Host lab.private.ts.net\n  HostName 127.0.0.1\n"
        f"Host *\n  StrictHostKeyChecking yes\n  UserKnownHostsFile {home}/known\n"
        "  GlobalKnownHostsFile /dev/null\n  IdentityFile none\n  IdentityAgent none\n"
        "  PreferredAuthentications publickey\n  BatchMode yes\n  ConnectTimeout 4\n"
    )
    # A missing IdentityAgent override fails here. There are no fallback keys.
    sock = str(home / "test agent.sock")
    env = dict(HOME=str(home), PATH=str(bin_dir) + ":/usr/bin:/bin",
               SAURUS_SSH_AGENT_SOCKET=sock, SAURUS_SSH_BATCH="1",
               SAURUS_SOCKET=str(home / "intentionally-missing"))
    address = f"ssh://fixture@127.0.0.1:{port}"
    cmd = [SAURUS, "-S", address]

    def run(*argv, expect=0):
        result = subprocess.run([*cmd, *argv], env=env, cwd=home, capture_output=True, timeout=9)
        if result.returncode != expect:
            raise RuntimeError(f"{argv[:2]} exited {result.returncode}: {result.stderr.decode()[:450]}")
        return result.stdout.decode()

    agent = subprocess.Popen(["/usr/bin/ssh-agent", "-D", "-a", sock], cwd=home,
                             stdout=subprocess.DEVNULL, env=env)
    try:
        for _ in range(100):
            if Path(sock).is_socket():
                break
            time.sleep(0.02)
        subprocess.run(["/usr/bin/ssh-add", "-"], input=key, timeout=4, check=True,
                       capture_output=True, env={**env, "SSH_AUTH_SOCK": sock})
        local = home / "client"
        local.mkdir()
        ti = [SAURUS, "terminfo", "host"]
        tenv = dict(HOME=str(local), PATH="/usr/bin:/bin", SSH_AUTH_SOCK=sock)
        subprocess.run([*ti, "install", f"fixture@127.0.0.1:{port}", "--", "-F", str(home / "config"),
                        "-o", "IdentityAgent=SSH_AUTH_SOCK"], env=tenv, cwd=local, timeout=6, check=True)
        assert json.loads(subprocess.check_output([*ti,"ls","--json"], env=tenv))["hosts"] == ["127.0.0.1"]
        assert next((home/".terminfo").rglob("xterm-saurus")).is_file()
        assert not (local/".terminfo").exists()
        print("OpenSSH installed the terminfo entry in the remote fixture and recorded it locally.")
        with endpoint(SAURUS) as desktop:
            profile = dict(env, SAURUS_HOME=str(desktop.home),
                           SAURUS_SOCKET=str(desktop.home / "server.sock"))

            def directory(*args):
                return subprocess.check_output(
                    [SAURUS, "--autostart=false", *args], cwd=desktop.home, env=profile,
                    timeout=9, text=True)

            directory("home", "set", address, "--label", "Workspace")
            assert json.loads(directory("home", "--json"))["home"]["endpoint"] == address
            directory("hosts", "add", "Lab", address)
            assert json.loads(directory("hosts", "list", "--json"))["hosts"][0]["from"] == "home"
            assert json.loads(directory("hosts", "check", "Lab", "--json"))["hosts"][0]["status"] == "reachable"
            directory("hosts", "remove", "Lab")
            directory("home", "unset")
            assert not json.loads(directory("hosts", "list", "--json"))["hosts"]
            print("Saved hosts and home server synchronization passed over loopback OpenSSH.")
        if os.environ.get("SAURUS_TEST_DESKTOP_PASTE") == "1":
            from check_reconnect import exercise as recover
            recover(remote, address, "OpenSSH", context=env)
        request = local / "shortcut request.json"
        request.write_text(json.dumps({"defaults": [{"name": "mac", "bindings": [
            {"keys": ["cmd+p", "e"], "action": "files"}
        ]}], "server_actions": "none"}))
        keymap = json.loads(run("keymap", "--request", str(request), "--json"))
        assert keymap["bindings"] == [{"keys": ["cmd+p", "e"], "action": "files", "source": "mac"}]
        assert keymap["config"]["path"] == str(remote.home / "init.lua")
        print("The client applied its local keymap request to the server over SSH.")
        result = json.loads(run("new", "ssh-test", "--shell=none", "--json", "--", "/bin/cat"))
        block = result["block_id"]
        assert json.loads(run("ls", "--json"))["sessions"][0]["label"] == "ssh-test"
        literal = "test's data | こんにちは"
        run("send", "-b", block, "--enter", literal)
        assert literal in run("capture", "-b", block, "--trim")
        run("run", "-s", "ssh-test", "--wait", "--shell=none", "--", "/bin/sh", "-c",
            'test "$1" = "-S" && test "$2" = "--server=a" && exit 12', "sh", "-S", "--server=a", expect=12)
        print("OpenSSH agent selection, explicit port, quoted input, literal flags and exit status passed.")
        with bridge(cmd, env, raw=True) as (send, _):
            assert send("server.version")["api_revision"] == 41
            assert send("session.attach_all", event_scope="all")["sessions"][0]["label"] == "ssh-test"
        print("SSH diagnostics queried the remote API and subscribed to events.")
        with bridge(cmd, env) as (send, until):
            send("saurus.subscribe", label="SSH test")
            until(lambda m: m.get("type") == "state" and m["state"]["sessions"][0]["label"] == "ssh-test")
            send("saurus.watch", blocks=[block])
            until(lambda m: m.get("type") == "replay" and m["block_id"] == block)
            send("block.method", block_id=block, method="write", args={"data": "over-ssh\r"})
            until(lambda m: m.get("type") == "output" and m["block_id"] == block)
        assert "over-ssh" in run("capture", "-b", block, "--trim")
        print("SSH desktop bridge restored a terminal and exchanged live PTY data.")
        (home / "local file").write_bytes(b"\x00data\n\xff")
        (home / "also.txt").write_bytes(b"two")
        run("insert", "-s", "ssh-test", "-b", block, "--", "local file", "also.txt")
        captured = run("capture", "-b", block, "--trim").replace("\n", "")
        assert captured.index(r"local\ file") < captured.index("also.txt")
        assert next((home / "state/uploads").rglob("local file")).read_bytes() == (home / "local file").read_bytes()
        print("SSH terminal upload inserted both files in order.")
        dest = (home / "Work folder").resolve()
        dest.mkdir()
        source = home / "Folder [1]"
        source.mkdir()
        (source / "example.txt").write_bytes(b"test")
        (dest / source.name).mkdir()
        target = json.loads(remote("new", "drop-shell", "--cwd", str(dest),
                                   "--json", "--shell=none", "--", "/bin/zsh", "-f"))
        pane = target["initial_windows"][0]["block_ids"][0]
        events = run("drop-file", "-s", target["session_id"], "-b", pane, "--cwd",
                     str(dest), "--", str(source)).splitlines()
        assert json.loads(events[-1]) == {"bytes": 4, "size": 4, "path": str(dest / "Folder [1] 2")}
        assert not list((dest / source.name).iterdir())
        assert (dest / "Folder [1] 2" / "example.txt").read_bytes() == b"test"
        print("A dropped folder used the OpenSSH socket forward and kept the original directory.")
        run("cp", "local file", ":/a remote file")
        run("cp", ":/a remote file", "download")
        assert (home / "download").read_bytes() == (home / "local file").read_bytes()
        print("OpenSSH scp round trip passed using a temporary SFTP root.")
        subprocess.run([sys.executable, str(ROOT / "scripts/check_forwards.py"), "--test-ssh", address, SAURUS],
                       env=env, check=True, timeout=24)

        remote("new", "site", "--shell=none", "--", "/bin/cat")
        forward_targets(cmd, remote, env)
        print("OpenSSH passed session-backed open and share with dynamic ports and URL rewriting.")

        # Authentication uses the disposable login key. The relay must use
        # a different fixture, even if its path contains spaces.
        _, terminal = shell(remote, "agent-path", "new", "agent-test")
        relay = str(home / "relay fixture.sock")
        def agent_rows():
            return json.loads(remote("forward", "ls", "-s", "agent-test", "--json"))["forwards"]

        # OpenSSH negotiates a session binding before sending application
        # traffic. Use a real, empty agent which handles that exchange.
        empty = subprocess.Popen(["/usr/bin/ssh-agent", "-D", "-a", relay],
                                 cwd=home, stdout=subprocess.DEVNULL, env=env)
        try:
            for _ in range(100):
                if Path(relay).is_socket():
                    break
                time.sleep(.02)
            assert Path(relay).is_socket()
            for end in ("close", "disconnect"):
                forward = subprocess.Popen(
                    [*cmd, "forward", "ssh-agent", "-s", "agent-test", "--agent", relay],
                    env=env, cwd=home, stdin=subprocess.DEVNULL, stderr=subprocess.PIPE)
                try:
                    for _ in range(100):
                        if forward.poll() is not None:
                            raise RuntimeError(forward.communicate()[1][:350])
                        if agent_rows():
                            break
                        time.sleep(.025)
                    row, = json.loads(run("forward", "ls", "-s", "agent-test", "--json"))["forwards"]
                    assert row["connect"] != relay
                    test = subprocess.run(["/usr/bin/ssh-add", "-l"], timeout=5,
                                          env=dict(env, SSH_AUTH_SOCK=terminal),
                                          capture_output=True)
                    assert test.returncode == 1 and b"no identities" in test.stdout, test.stderr
                    if end == "close":
                        run("forward", "close", "-s", "agent-test", row["block_id"])
                    else:
                        forward.terminate()
                    forward.wait(timeout=5)
                    for _ in range(100):
                        if not agent_rows():
                            break
                        time.sleep(.025)
                    assert not agent_rows()
                finally:
                    if forward.poll() is None:
                        forward.kill()
                        forward.wait()
            print("OpenSSH used the selected relay socket and cleaned up on close and disconnect.")
        finally:
            empty.terminate()
            empty.wait(timeout=4)

        if os.environ.get("SAURUS_TEST_DESKTOP_PASTE") == "1":
            from check_image_paste import check as check_paste
            from check_previews import check as check_preview
            check_paste(remote, address, env)
            check_preview(remote, address, env)
            if reference:
                # A stock Rex Server can be reached through OpenSSH socket
                # forwarding. No Saurus helper runs on the Rex side.
                forwarded = home / "reference.sock"
                target = reference.home / "server.sock"
                tunnel = subprocess.Popen(["/usr/bin/ssh", "-N", "-T", "-F", str(home / "config"),
                        "-o", "ExitOnForwardFailure=yes", "-o", f'IdentityAgent="{sock}"',
                        "-p", str(port), "-L", f"{forwarded}:{target}", "fixture@127.0.0.1"],
                        cwd=home, env=env, stdin=subprocess.DEVNULL)
                try:
                    for _ in range(150):
                        if forwarded.is_socket() or tunnel.poll() is not None:
                            break
                        time.sleep(0.02)
                    assert forwarded.is_socket() and tunnel.poll() is None
                    check_paste(reference, "unix://" + str(forwarded))
                    check_preview(reference, "unix://" + str(forwarded))
                    print("Rex Server received both images over an authenticated OpenSSH socket forward.")
                finally:
                    tunnel.terminate()
                    tunnel.wait(timeout=4)

        # Exercise OpenSSH's actual ProxyCommand and scp's subprocess using a
        # fixed, synthetic peer. The guest test covers the real tsnet side.
        helper = home / "helper with spaces"
        shutil.copy2(SAURUS, helper)
        cmd = [helper, "-S", f"ssh://fixture@lab.private.ts.net:{port}"]
        env["SAURUS_SOCKET"] = str(home / "route.sock")
        assert json.loads(run("ls", "--json"))["sessions"][0]["label"] == "ssh-test"
        run("cp", "local file", ":/routed")
        run("cp", ":/routed", "routed download")
        assert (home / "routed download").read_bytes() == (home / "local file").read_bytes()
        assert (home / "routed streams").read_text() == "xxx"
        print("OpenSSH and both SFTP directions used the embedded route helper.")
    finally:
        agent.terminate()
        agent.wait(timeout=4)


async def main(remote, reference):
    identity = asyncssh.generate_private_key("ssh-ed25519")
    host = asyncssh.generate_private_key("ssh-ed25519")
    root = remote.home / "sftp"
    root.mkdir()

    class Fixture(asyncssh.SSHServer):
        def public_key_auth_supported(self):
            return True

        def validate_public_key(self, username, key):
            return username == "fixture" and key == identity.convert_to_public()

        def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
            return dest_host == "127.0.0.1"

        def unix_connection_requested(self, dest_path):
            return any(lab and dest_path == str(lab.home / "server.sock") for lab in (remote, reference))

        def server_requested(self, listen_host, listen_port):
            return listen_host in ("127.0.0.1", "localhost")

    class FileServer(asyncssh.SFTPServer):
        def exit(self):
            # OpenSSH scp also checks the SSH subsystem exit status at EOF.
            self.channel.exit(0)

    async def session(proc):
        args = shlex.split(proc.command or "")
        if args == ["tic","-x","-o","$HOME/.terminfo","-"]:
            command = ["/usr/bin/tic", "-x", "-o", str(remote.home/".terminfo"), "-"]
        elif args == ["cat"]:
            command = ["/bin/cat"]
        elif len(args) < 2 or args[0] != "saurus" or args[1] not in {"bridge", "new", "ls", "send", "capture", "run", "insert-stream", "preview-stream", "forward", "whoami"}:
            proc.exit(127)
            return
        else:
            command = [SAURUS, *args[1:]]
        pipe = asyncio.subprocess.PIPE
        child_env = dict(remote.env)
        child_env.pop("SSH_AUTH_SOCK", None)
        relay_path = proc.channel.get_agent_path()
        if relay_path:
            assert args[1:3] == ["forward", "ssh-agent"]
            child_env["SSH_AUTH_SOCK"] = relay_path
        child = await asyncio.create_subprocess_exec(
            *command, cwd=remote.home, env=child_env,
            stdin=pipe, stdout=pipe, stderr=pipe)
        try:
            await proc.redirect(stdin=child.stdin, stdout=child.stdout, stderr=child.stderr)
            proc.exit(await asyncio.wait_for(child.wait(), 12))
            await proc.wait_closed()
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()

    async with asyncssh.listen("127.0.0.1", 0, server_factory=Fixture, config=None,
                               server_host_keys=[host], process_factory=session, encoding=None,
                               sftp_factory=lambda chan: FileServer(chan, chroot=str(root))) as listener:
        async def proxy(reader, writer):
            peer = None
            try:
                request = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 4)
                lines = request.decode("ascii").split("\r\n")
                assert f"Saurus-Target: lab.private.ts.net:{listener.get_port()}" in lines
                if lines[0] == "HEAD /api/saurus/tailnet HTTP/1.1":
                    writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
                    await writer.drain()
                    return
                assert lines[0] == "GET /api/saurus/tailnet HTTP/1.1"
                assert "Upgrade: saurus.tailnet.v1" in lines
                incoming, peer = await asyncio.open_connection("127.0.0.1", listener.get_port())
                with (remote.home / "routed streams").open("a") as log:
                    log.write("x")
                writer.write(b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n"
                             b"Upgrade: saurus.tailnet.v1\r\n\r\n")
                await writer.drain()

                async def relay(src, dest):
                    while data := await src.read(32768):
                        dest.write(data)
                        await dest.drain()
                    dest.write_eof()

                await asyncio.gather(relay(reader, peer), relay(incoming, writer))
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                if peer:
                    peer.close()
                writer.close()

        async with await asyncio.start_unix_server(proxy, path=remote.home / "route.sock"):
            await asyncio.to_thread(exercise, remote, listener.get_port(), identity.export_private_key(),
                                    host.export_public_key(), reference)


if __name__ == "__main__":
    test_rex = os.environ.get("SAURUS_TEST_DESKTOP_PASTE") == "1" and os.access(REX, os.X_OK)
    with endpoint(SAURUS) as target, (endpoint(REX) if test_rex else nullcontext()) as reference:
        asyncio.run(main(target, reference))
