"""Exercise Saurus's AppleScript, Finder and Shortcuts interfaces in a disposable app."""
from pathlib import Path
import json
import os
import platform
import plistlib
import shutil
import subprocess
import tempfile
import uuid
import xml.etree.ElementTree as ET

from compare import ROOT, REX, SAURUS, endpoint


def terminology(path):
    # Terminology shared by scripts. Internal Cocoa class names and help
    # text belong to the individual app.
    def term(node):
        keys = ("name", "code", "type", "list", "optional", "access", "command", "extends")
        return (node.tag, tuple(node.get(key, "") for key in keys),
                sorted(term(child) for child in node if child.tag not in ("cocoa", "access-group")))
    return sorted(term(item) for suite in ET.parse(path).getroot() for item in suite)


def check_dictionary():
    actual = ROOT / "scripts/Saurus.sdef"
    expected = Path("/Applications/Rex.app/Contents/Resources/Rex.sdef")
    assert terminology(actual) == terminology(expected), "Scripting dictionary has drifted"
    print("Matched the installed Rex AppleScript terms, codes, arguments and types.")


def shortcuts(resources):
    text = (resources / "Metadata.appintents/extract.actionsdata").read_text()
    catalog = json.loads(text.replace("Saurus", "Rex"))
    # Exclude compiler-specific names, help text and artwork.
    def fields(items):
        rows = []
        for p in items:
            metadata = p.get("typeSpecificMetadata", [])
            rows.append((p.get("name", p.get("identifier")), p["isOptional"], p["valueType"],
                         dict(zip(metadata[::2], metadata[1::2]))))
        return rows
    return (
        {k: (v["openAppWhenRun"], fields(v["parameters"]), v.get("outputType"))
         for k, v in catalog["actions"].items()},
        {k: fields(v["properties"]) for k, v in catalog["entities"].items()},
        {v["actionIdentifier"]: len(v["phraseTemplates"]) for v in catalog["autoShortcuts"]},
    )


def check_shortcuts(resources):
    actual = shortcuts(resources)
    expected = shortcuts(Path("/Applications/Rex.app/Contents/Resources"))
    assert actual == expected, "Shortcuts inputs, outputs or suggested actions have drifted"
    print("Matched the installed Rex Shortcuts catalog with", len(actual[0]), "actions.")


def compile_probe(directory):
    products = Path(os.environ.get("SAURUS_TEST_PRODUCTS", ROOT / ".build/debug"))
    app = directory / "Saurus Probe.app"
    contents = app / "Contents"
    for sub in ("MacOS", "Resources", "Helpers", "Frameworks"):
        (contents / sub).mkdir(parents=True)
    info = plistlib.loads((ROOT / "scripts/Info.plist").read_bytes())
    info.update(CFBundleName="Saurus Probe", CFBundleIdentifier="local.saurus.probe." + uuid.uuid4().hex,
                LSBackgroundOnly=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    shutil.copy(ROOT / "scripts/Saurus.sdef", contents / "Resources")
    subprocess.run([ROOT / "scripts/app-intents.sh", products, contents / "Resources", "--required"], check=True)
    check_shortcuts(contents / "Resources")
    shutil.copy(SAURUS, contents / "Helpers/saurus")
    for name in ("GhosttyKit_GhosttyTerminal.bundle", "Saurus_Saurus.bundle"):
        shutil.copytree(products / name, contents / "Resources" / name)
    shutil.copytree(products / "Sparkle.framework", contents / "Frameworks/Sparkle.framework", symlinks=True)
    (objects,) = (products / "ExecutableModules").glob("Saurus-*-testable.o")
    exe = contents / "MacOS/Saurus"
    subprocess.run(["swiftc", "-module-name", "AutomationProbe", "-parse-as-library", "-target", platform.machine() + "-apple-macosx15.0",
                    "-I", products, "-I", products / "include", "-F", products, "-L", products,
                    ROOT / "scripts/AutomationProbe.swift", objects, *products.glob("*.o"),
                    "-lghostty", "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker",
                    "@executable_path/../Frameworks", "-o", exe], check=True)
    subprocess.run(["codesign", "-fs", "-", app], check=True)
    return exe


def cold_open(exe):
    with endpoint(SAURUS) as lab:
        lab("new", "Desk", "--shell=none", "--", "/bin/cat")
        folder = (lab.home / "Folder from Finder").resolve()
        folder.mkdir()
        env = {key: lab.env[key] for key in ("HOME", "SHELL", "ZDOTDIR", "SAURUS_SOCKET", "SAURUS_HOME",
                                             "SAURUS_CONFIG", "XDG_CONFIG_HOME", "XDG_STATE_HOME")}
        env.update(CFFIXED_USER_HOME=str(lab.home), SAURUS_PROBE_COLD=str(folder))
        log = lab.home / "stderr"
        args = ["/usr/bin/open", "-ngjW", "--stderr", str(log)]
        for key, value in env.items():
            args.extend(["--env", f"{key}={value}"])
        subprocess.run([*args, "-a", exe.parents[2], folder], check=True, timeout=20)
        if not (folder / "opened").exists():
            print(log.read_text()[-1000:] if log.is_file() else "no logs")
            print(lab("session","inspect","Desk","--json")[:520])
            raise AssertionError("missing cold launch folder")
        assert (folder / "opened").read_text() == "yes"
        print("Launch Services opened a directory in a new tab on cold launch.")


def exercise(exe, server):
    with endpoint(SAURUS) as local, endpoint(server) as remote:
        local("new", "Desk", "--shell=none", "--", "/bin/cat")
        remote("new", "Build", "--shell=none", "--", "/bin/cat")
        local("api", "call", "hosts.put", json.dumps(
            {"host": {"label": "Studio", "endpoints": [remote.address]}}))
        (local.home / "init.lua").write_text("""
rex.action{name="probe_record",title="Record Probe",run=function(ctx)
  local f=assert(io.open(os.getenv("HOME").."/context","w"))
  f:write(ctx.server.." "..ctx.session_id)
  f:close()
end}
rex.action{name="probe_shortcut",title="Record Shortcut",run=function(ctx)
  local f=assert(io.open(os.getenv("HOME").."/shortcut","w"))
  f:write(ctx.server.." "..ctx.session_id)
  f:close()
end}
""")
        local("config", "reload")
        base = local.home / "Saurus's $folder"
        folder = remote.home / "Remote Folder"
        base.mkdir()
        folder.mkdir()
        env = dict(local.env, CFFIXED_USER_HOME=str(local.home), SAURUS_PROBE_FOLDER=str(base),
                   SAURUS_PROBE_REMOTE=str(folder), TMPDIR=str(local.home))
        subprocess.run([exe], cwd=local.home, env=env, check=True, timeout=45)
        view = json.loads(remote("session", "inspect", "Remote Test", "--json"))
        assert (local.home / "context").read_text() == "Studio " + view["session_id"]
        for host, session, work, expected in [
            (local, "Script Test", base, ["first", "second"]),
            (remote, "Remote Test", folder, ["remote"]),
        ]:
            state = json.loads(host("session", "inspect", session, "--json"))
            assert len(state["windows"]) == len(expected)
            for tab, name in zip(state["windows"], expected):
                marker = work / (name + "-path")
                assert Path(marker.read_text().strip()).resolve() == work.resolve()
                text = host("capture", "-b", tab["focused_block_id"], "--trim")
                assert name + "-marker" in text, (name, text[:120])
        shortcut = json.loads(remote("session", "inspect", "Shortcut Test", "--json"))
        assert (local.home / "shortcut").read_text() == "Studio " + shortcut["session_id"]
        assert len(shortcut["windows"]) == 2
        for tab, marker in zip(shortcut["windows"], ["shortcut-one", "shortcut-two --ok"]):
            text = remote("capture", "-b", tab["focused_block_id"], "--trim")
            assert marker in text, (marker, text[:120])
        print("Scripted Saurus with", Path(server).name, "and checked all five retained PTYs.", flush=True)


if __name__ == "__main__":
    check_dictionary()
    with tempfile.TemporaryDirectory(prefix="saurus-automation-probe.", dir="/tmp") as temp:
        executable = compile_probe(Path(temp))
        cold_open(executable)
        for server in (SAURUS, REX):
            exercise(executable, server)
