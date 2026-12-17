"""Use a named private pasteboard, a native terminal view and a real PTY."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time

from check_input import COLLECT
from check_remote_latency import delayed
from compare import endpoint, ROOT, SAURUS, REX


def check(lab, address=None, env=None, order=None):
    out = lab.home / "paste.raw"
    expected = lab.home / "expected.png"
    activity = lab.home / "paste-temporary"
    activity.mkdir(exist_ok=True)
    local = order == "local"
    if local:
        for name in ("one photo.png", "two.png"):
            (lab.home / name).touch()
    lab("new", "image-paste", "--shell=none", "--", sys.executable, "-c", COLLECT, str(out),
        "bracketed" if local else "plain")
    neighbor = lab.home / "neighbor.raw"
    slow = order in ("success", "fail")
    if slow:
        lab("new", "neighbor", "--shell=none", "--", sys.executable, "-c", COLLECT, str(neighbor), "plain")
    for _ in range(200):
        if out.exists() and (not slow or neighbor.exists()):
            break
        time.sleep(0.01)
    assert out.exists() and (not slow or neighbor.exists())
    settings = dict(lab.env, **(env or {}))
    settings.update(SAURUS_PASTE_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                    SAURUS_PASTE_ADDRESS=address or lab.address,
                    SAURUS_PASTE_FIXTURE=str(expected), TMPDIR=str(activity))
    if local:
        settings["SAURUS_LOCAL_INSERT"] = "1"
    if slow:
        # Hold the first transfer until the unrelated terminal reports its
        # input. A second concurrent insert would go through immediately.
        wrapper = lab.home / "held-helper"
        wrapper.write_text(f"""#!/bin/sh
if [ "$3" = insert ] && mkdir "{lab.home}/first" 2>/dev/null; then
    i=0
    while [ ! -e "{lab.home}/release" ]; do
        i=$((i+1))
        if [ "$i" -gt 400 ]; then exit 1; fi
        sleep 0.02
    done
    if [ {shlex.quote(order)} = fail ]; then
        echo "Upload interrupted" >&2
        exit 1
    fi
fi
exec {shlex.quote(settings["SAURUS_TEST_HELPER"])} "$@"
""")
        wrapper.chmod(0o700)
        settings.update(SAURUS_PASTE_ORDER=order, SAURUS_TEST_HELPER=str(wrapper))
    # SwiftPM needs its toolchain path even when the SSH fixture restricts PATH.
    settings["PATH"] += ":" + os.environ["PATH"]
    run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopImagePaste"],
                         env=settings, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, timeout=70)
    raw = out.read_bytes()
    assert run.returncode == 0 and "desktopImagePaste() passed" in run.stdout, (raw, run.stdout[-1500:])
    assert not list(activity.glob("Saurus-Paste-*"))
    if local:
        pasted = "".join(f"\x1b[200~'{lab.home}/{name}' \x1b[201~a" for name in ("one photo.png", "two.png"))
        assert raw == (pasted + "\r").encode(), raw
        print("Local files and typing arrived in order in bracketed paste mode.")
        return
    if slow:
        assert (lab.home / "first").is_dir() and neighbor.read_bytes() == b"g"
        files = sorted((lab.home / "state/uploads").rglob("Image.*"))
        if order == "fail":
            assert raw == b"z" and not files, (raw, files)
        else:
            assert len(files) == 2 and raw.endswith(b"\r"), (raw, files)
            png, = [p for p in files if p.suffix == ".png"]
            jpeg, = [p for p in files if p.suffix in (".jpeg", ".jpg")]
            assert png.read_bytes() == expected.read_bytes() and jpeg.read_bytes().startswith(b"\xff\xd8")
            assert raw == f"{png} na{jpeg} b\r".encode(), raw
        print(f"Image paste ({order}) preserved per-pane typing and tab switching via {address}.")
        return
    assert not set(raw).intersection(b"\r\n"), raw
    paths = sorted((lab.home / "state/uploads").rglob("Image.png"))
    assert len(paths) == 2, (paths, raw)
    # Each upload already supplies its own trailing separator.
    received = shlex.split(raw.decode())
    assert raw.endswith(b" ") and sorted(received) == list(map(str, paths)), raw
    assert any(p.read_bytes() == expected.read_bytes() for p in paths)
    for file in paths:
        data = file.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n" and data[16:24] == b"\x00\x00\x00\x03\x00\x00\x00\x02"
    print(f"Command-V PNG and menu TIFF reached the original pane via {address or lab.address} without Return.")


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        with endpoint(binary) as lab:
            check(lab)
        with endpoint(binary) as lab:
            check(lab, order="local")
        for order in ("success", "fail"):
            with endpoint(binary) as lab, delayed(lab, .120) as address:
                check(lab, address, order=order)
