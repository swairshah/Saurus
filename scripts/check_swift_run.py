"""Exercise the real SwiftPM launch path with an isolated server."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import time
from compare import endpoint, ROOT, SAURUS


def check():
    with endpoint(SAURUS) as lab:
        lab("new", "runner", "--shell=none", "--", "/bin/cat")
        env = {k: v for k, v in os.environ.items() if not k.startswith(("REX_", "SAURUS_"))}
        env["SAURUS_TEST_SWIFT_RUN"] = "1"
        for key in ("SAURUS_HOME", "SAURUS_SOCKET", "SAURUS_CONFIG", "ZDOTDIR", "SHELL"):
            env[key] = lab.env[key]
        log = lab.home / "swift-run.log"
        with log.open("wb") as stream:
            proc = subprocess.Popen(["swift", "run"], env=env, cwd=ROOT, stdout=stream,
                                    stderr=stream, start_new_session=True)
        try:
            end = time.monotonic() + 150
            while time.monotonic() < end and proc.poll() is None:
                clients = json.loads(lab("client", "ls", "--json"))["clients"]
                if any(c["info"]["kind"] == "app" for c in clients):
                    time.sleep(1)
                    command = subprocess.check_output(["ps", "-p", str(proc.pid), "-o", "comm="], text=True).strip()
                    assert "Saurus.app/Contents/MacOS/Saurus" in command, command
                    app = Path(command).parents[2]
                    assert app.parent.parent.resolve() == lab.home.resolve()
                    assert app.parent.name.startswith("launch-check.")
                    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
                    suffix = app.parent.suffix
                    assert info["CFBundleIdentifier"] == "local.saurus.development.test" + suffix
                    assert not {"CFBundleURLTypes", "CFBundleDocumentTypes", "NSServices"} & info.keys()
                    assert info["CFBundleDisplayName"] == "Saurus Launch Check"
                    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
                    assert (app / "Contents/Helpers/saurus").is_file()
                    icon = (ROOT / "dist/Saurus.app/Contents/Resources/Saurus.icns").read_bytes()
                    for bundle in (app, ROOT / "dist/Saurus.app", ROOT / "dist/SaurusServer.app"):
                        contents = bundle / "Contents"
                        name = plistlib.loads((contents / "Info.plist").read_bytes())["CFBundleIconFile"]
                        assert (contents / "Resources" / (name + ".icns")).read_bytes() == icon, bundle
                    print("SwiftPM, Saurus and the standalone server share the same app icon")
                    print("SwiftPM app connected to a private server using its packaged helper")
                    break
                time.sleep(0.35)
            else:
                raise RuntimeError(log.read_text(errors="replace")[-2500:])
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
    assert not app.exists()
    print("Launch check left no test app for macOS to reopen")


if __name__ == "__main__":
    check()
