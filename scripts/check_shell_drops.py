#!/usr/bin/env python3
"""Exercise Finder drops on private shell panes, including a canceled upload."""
from contextlib import contextmanager
import os
from pathlib import Path
import socket
import socketserver
import subprocess
import tempfile
import threading
import time

from compare import endpoint, ROOT, REX, SAURUS


@contextmanager
def paced(lab):
    # Slow the client-to-server direction so the Swift test can cancel after
    # real payload bytes arrive. Every application message passes unchanged.
    class Relay(socketserver.BaseRequestHandler):
        def handle(self):
            def pump(src, dst, delay):
                try:
                    while data := src.recv(16384):
                        dst.sendall(data)
                        if delay:
                            time.sleep(.004)
                except OSError:
                    pass
                finally:
                    try:
                        dst.shutdown(socket.SHUT_WR)
                    except OSError:
                        pass

            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
                server.connect(str(lab.home / "server.sock"))
                upload = threading.Thread(target=pump, args=(self.request, server, True), daemon=True)
                upload.start()
                pump(server, self.request, False)
                upload.join(timeout=2)

    path = str(lab.home / "paced.sock")
    with socketserver.ThreadingUnixStreamServer(path, Relay) as listener:
        listener.daemon_threads = True
        task = threading.Thread(target=listener.serve_forever, daemon=True)
        task.start()
        try:
            yield "unix://" + path
        finally:
            listener.shutdown()
            task.join()


def check(server):
    with endpoint(server) as lab, paced(lab) as address, tempfile.TemporaryDirectory(
            dir=os.environ.get("SAURUS_DROP_ROOT", lab.home)) as target:
        source = lab.home / "Finder"
        dest = Path(target).resolve()
        source.mkdir()
        name = "report [2]'.pdf"
        (dest / name).write_bytes(b"old")
        (dest / "Project").mkdir()
        (dest / "Project" / "keep").touch()
        # Rex limits a directory reply by encoded size. Both conflict
        # checks must still work when the first listing is incomplete.
        unrelated = {f"other-{i:03d}-" + "f" * 148 for i in range(360)}
        for item in unrelated:
            (dest / item).touch()
        (source / name).write_bytes(b"new")
        (source / "Skip").touch()
        (source / "one").write_bytes(b"1")
        (source / "two").write_bytes(b"2")
        with (source / "Big file").open("wb") as f:
            f.truncate(8 * 1024 * 1024)
        (source / "Project" / "empty").mkdir(parents=True)
        (source / "Project" / name).write_bytes(b"hello")
        (source / "Project" / "link").symlink_to(name)
        # Stay in the foreground as a real shell. Record input verbatim
        # with shell builtins, without running anything from the paste.
        record = """
            stty raw -echo
            printf '\\033[?2004h'
            exec 3>"$1"
            while read -rk 1 ch; do
                if [[ "$ch" = '!' ]]; then
                    cd "$2" && print -rn -- "$PWD" > "$1.changed"
                else
                    print -rn -- "$ch" >&3
                fi
            done
        """
        for pane in ("drop", "other"):
            lab("new", pane, "--cwd", str(dest), "--shell=none", "--", "/bin/zsh", "-fc",
                record, "record", str(lab.home / (pane + ".raw")), str(lab.home))
        env = dict(lab.env, SAURUS_DROP_SOURCE=str(source), SAURUS_DROP_FOLDER=str(dest),
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()), SAURUS_DROP_LAB=address)
        if proof := os.environ.get("SAURUS_DROP_PROOF"):
            env["SAURUS_DROP_PROOF"] = proof
        result = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopShellDrops"],
                                cwd=ROOT, env=env, capture_output=True, text=True, timeout=65)
        assert result.returncode == 0 and "desktopShellDrops() passed" in result.stdout + result.stderr, (
            result.stdout + result.stderr)[-2500:]
        data = (lab.home / "drop.raw").read_bytes().decode()
        assert (lab.home / "other.raw").read_bytes() == b"g"
        assert Path((lab.home / "drop.raw.changed").read_text()).resolve() == lab.home.resolve()
        assert not (lab.home / "Big file").exists()
        def pasted(*names):
            quoted = " ".join("'" + str(dest / n).replace("'", "'\\''") + "'" for n in names)
            return "\x1b[200~" + quoted + " \x1b[201~"

        first = pasted("report [2]' 2.pdf", "Project 2")
        assert data == first + pasted("one") + "a" + pasted("two") + "b\r", repr(data)
        assert (dest / name).read_bytes() == b"old" and (dest / "Project" / "keep").is_file()
        assert (dest / "report [2]' 2.pdf").read_bytes() == b"new"
        assert (dest / "Project 2" / "empty").is_dir()
        assert (dest / "Project 2" / "link").is_symlink()
        assert (dest / "Project 2" / "link").read_bytes() == b"hello"
        assert {p.name for p in dest.iterdir()} == unrelated | {
            name, "Project", "report [2]' 2.pdf", "Project 2", "one", "two"}
        print(f"{Path(server).name} preserved both names, canceled active and queued items, "
              "ordered bracketed pastes and typing, and discarded Return after a partial or failed drop.", flush=True)


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        check(binary)
