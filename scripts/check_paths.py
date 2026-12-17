"""Compare the path browser's list_dir results on the same disposable filesystem."""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import subprocess
import sys
import time

from compare import REX, ROOT, SAURUS, endpoint
from check_remote_latency import delayed
from reverse import bridge


def fixture(root):
    here = root / "Inside"
    here.mkdir()
    (root / "Stale").mkdir()
    for name in ("App", ".hidden", "Project 2", "Project 10", "a folder", "Ωmega", "Empty"):
        (here / name).mkdir()
    for name in ("a.swift", "App.swift", ".gitignore", "o'neil", "π.txt", "Z", 'a"b', "a&b"):
        (here / name).touch()
    for name, dest in (("alias", "App"), ("link", "a.swift"), ("missing link", "missing"),
                       ("loop", "loop"), ("up", "..")):
        (here / name).symlink_to(dest)
    os.mkfifo(here / "fifo")
    (here / "Private").mkdir(mode=0)
    large = here / "Large"
    large.mkdir()
    # Include non-ASCII names and characters escaped in JSON. Two listings
    # with the same name count can have different byte lengths.
    for i in range(2050):
        (large / f"0{i:04}").touch()
    for i in range(300):
        (large / ("π&" + '"x' * 72 + str(i))).touch()
    for n in (1, 20, 70, 172):
        (here / ("x" * n)).symlink_to("Large")
    return here


def inspect(server, here):
    with endpoint(server) as lab:
        # The foreground job really changes directories. Its OSC 7 report
        # deliberately points elsewhere, like a stale shell integration.
        job = """import os, sys
os.chdir('Inside')
os.write(1, b'\\x1b]7;file://localhost' + os.fsencode(sys.argv[1]) + b'\\x07')
sys.stdin.read()
"""
        session = json.loads(lab("new", "Paths", "--json", "--cwd", str(here.parent),
                                 "--shell=none", "--", sys.executable, "-c", job,
                                 str(here.parent / "Stale")))
        pane = dict(session_id=session["session_id"], block_id=session["initial_windows"][0]["block_ids"][0])
        with bridge([SAURUS, "-S", lab.address], lab.env, raw=True) as (send, _):
            send("session.attach_all", event_scope="all")

            def call(method, **args):
                return send("block.method", **pane, method=method, args=args)

            for _ in range(150):
                if call("pwd").get("pwd", "").endswith("/Stale"):
                    break
                time.sleep(.02)
            else:
                raise AssertionError("Missing fixture OSC 7")
            assert call("process")["foreground"]["cwd"] == str(here)
            queries = [{}, {"files": True}]
            queries += [dict(path=p, files=True) for p in
                        (".", "..", "Empty", str(here) + "///", "App/../App", "./App/..", "alias",
                         "a.swift", "a.swift/not-a-folder", "missing", "missing link", "Private",
                         "does not exist", "~/", "~", "up/Inside")]
            queries += [dict(prefix=p, files=include) for p in ("a", "AP", ".", "ω", "no-match", " ", "π")
                        for include in (False, True)]
            queries += [dict(prefix="project", limit=n) for n in (-1, 0, 1, 2, 3)]
            queries += [dict(path=p, files=True, prefix=prefix, limit=10000)
                        for p in ("Large", "x", "x" * 20, "x" * 70, "x" * 172)
                        for prefix in ("", "π", "0", "0200")]
            results = []
            for args in queries:
                row = call("list_dir", **args)
                assert row.pop("home") == str(lab.home)
                if args.get("path") in ("~", "~/"):
                    assert row["path"] == str(lab.home)
                    continue  # server-specific files in each private home
                results.append((args, row))
            return results


def check():
    with TemporaryDirectory(prefix="saurus-paths.", dir="/tmp") as tmp:
        here = fixture(Path(tmp).resolve())
        try:
            reference = inspect(REX, here)
            actual = inspect(SAURUS, here)
        finally:
            (here / "Private").chmod(0o700)
        assert reference[0][1]["path"] == str(here)
        assert any(x["truncated"] and len(x["entries"]) > 1000 for _, x in reference)
        assert len(reference) == len(actual)
        for (args, expected), (ours, got) in zip(reference, actual):
            assert ours == args
            if expected != got:
                def summary(row):
                    entries = row.pop("entries")
                    return row, len(entries), entries[:2], entries[-1:]
                raise AssertionError((args, summary(expected), summary(got)))
        print(f"Matched Rex on {len(actual)} directory queries and both home paths, including live cwd, "
              "symlinks, ordering and truncated results.")


def desktop(binary):
    with endpoint(binary) as lab, delayed(lab, .12) as address:
        folder = (lab.home / "Paths").resolve()
        folder.mkdir()
        for i in range(625):
            (folder / f"Project {i}").mkdir()
        (folder / "loop").symlink_to("loop")
        (folder / "O'Brien.txt").touch()
        (folder / "Other.txt").touch()
        output = lab.home / "input"
        # Record the exact bytes received by the pane. Never execute a cd.
        lab("new", "Picker", "--cwd", str(folder), "--shell=none", "--", "/bin/sh", "-c",
            'stty raw -echo && exec /bin/cat > "$1"', "picker", str(output))
        env = dict(lab.env, SAURUS_PATH_LAB=address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_PATH_ROOT=str(folder), SAURUS_PATH_INPUT=str(output))
        run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopPathPicker"],
                             cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, timeout=45)
        assert run.returncode == 0 and "desktopPathPicker() passed" in run.stdout, run.stdout[-2500:]
        print(f"{Path(binary).name} path picker handled delayed replies, cancellation and errors at 120 ms RTT.")


if __name__ == "__main__":
    check()
    if "--desktop" in sys.argv:
        for binary in (SAURUS, REX):
            desktop(binary)
