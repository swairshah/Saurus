"""Check native Quick Look against the active terminal, including over SSH."""
from pathlib import Path
import json
import os
import subprocess

from compare import endpoint, ROOT, REX, SAURUS


def check(lab, address=None, env=None):
    folder = lab.home / "preview files"
    folder.mkdir()
    (folder / "folder").mkdir()
    (folder / "folder/First.txt").write_text("First\n")
    (folder / "Weekly Notes [12].md").write_bytes(b"A" * 256002)
    (folder / "Zoe's letter.txt").touch()
    activity = lab.home / "preview-temporary"
    activity.mkdir()
    lab("new", "link-target", "--shell=none", "--", "/bin/cat")
    session = json.loads(lab("new", "preview-lab", "--json", "--cwd", str(folder),
                             "--shell=none", "--", "/bin/cat"))
    block = session["initial_windows"][0]["block_ids"][0]
    large = folder / "Many"
    large.mkdir()
    files = [f"{i:04}-" + "x" * 100 + ".md" for i in range(480)]
    for name in files:
        (large / name).touch()
    (large / "Alias.md").symlink_to(files[0])
    (large / "Directory.md").mkdir()
    listing = json.loads(lab("block", "call", "list_dir",
                             '{"path":"Many","files":true,"limit":2000}', "-b", block))
    assert listing["status"] == "ok" and listing["truncated"]
    listed = {entry["name"] for entry in listing["entries"]}
    first = next(name for name in files if name in listed)
    last, other = [name for name in files if name not in listed][:2]
    settings = dict(lab.env, **(env or {}))
    settings.update(SAURUS_PREVIEW_LAB="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                    SAURUS_PREVIEW_ADDRESS=address or lab.address, TMPDIR=str(activity),
                    SAURUS_PREVIEW_FILES=json.dumps([first, last, other]))
    settings["PATH"] += ":" + os.environ["PATH"]
    run = subprocess.run(["swift", "test", "--skip-build", "--filter", "desktopPreview"],
                         env=settings, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, timeout=70)
    assert run.returncode == 0 and "desktopPreview() passed" in run.stdout, run.stdout[-2600:]
    assert not list(activity.glob("Saurus-Preview-*"))
    print(f"Quick Look resolved paths beyond a truncated listing, copied a link, navigated and cleaned up via {address or lab.address}.")
    print("Command-click on a wrapped pane URL respected Never and switched sessions with Always.")


if __name__ == "__main__":
    for binary in (SAURUS, REX):
        with endpoint(binary) as lab:
            check(lab)
