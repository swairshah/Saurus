"""Use a named private pasteboard, a native terminal view and a real PTY."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time

from check_input import COLLECT
from compare import endpoint, ROOT, SAURUS, REX


def check(lab, address=None, env=None):
    out = lab.home / "paste.raw"
    expected = lab.home / "expected.png"
    activity = lab.home / "paste-temporary"
    activity.mkdir(exist_ok=True)
    lab("new", "image-paste", "--shell=none", "--", sys.executable, "-c", COLLECT, str(out), "plain")
    for _ in range(200):
        if out.exists():
            break
        time.sleep(0.01)
    assert out.exists()
    settings = dict(lab.env, **(env or {}))
    settings.update(SAURUS_PASTE_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                    SAURUS_PASTE_ADDRESS=address or lab.address,
                    SAURUS_PASTE_FIXTURE=str(expected), TMPDIR=str(activity))
    # SwiftPM needs its toolchain path even when the SSH fixture restricts PATH.
    settings["PATH"] += ":" + os.environ["PATH"]
    run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopImagePaste"],
                         env=settings, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, timeout=70)
    assert run.returncode == 0 and "desktopImagePaste() passed" in run.stdout, run.stdout[-1500:]
    raw = out.read_bytes()
    assert not set(raw).intersection(b"\r\n"), raw
    paths = sorted((lab.home / "state/uploads").rglob("Image.png"))
    assert len(paths) == 2, (paths, raw)
    # The two consecutive paste events need no separator or trailing newline.
    received = shlex.split(raw.decode())
    assert "".join(received) in [str(a) + str(b) for a, b in (paths, reversed(paths))], raw
    assert any(p.read_bytes() == expected.read_bytes() for p in paths)
    for file in paths:
        data = file.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n" and data[16:24] == b"\x00\x00\x00\x03\x00\x00\x00\x02"
    assert not list(activity.glob("Saurus-Paste-*"))
    print(f"Command-V PNG and menu TIFF reached the original pane via {address or lab.address} without Return.")


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        with endpoint(binary) as lab:
            check(lab)
