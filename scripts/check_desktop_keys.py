"""Run native NSEvent handlers, a local Lua VM and a PTY together."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

from check_input import COLLECT
from check_local_server import bind_home

from compare import ROOT, REX, SAURUS, endpoint

LISTS = """rex.bind("switcher/j", "client.list.next")
rex.bind("palette/j", "client.list.previous")
rex.bind("activity/g>j", "client.list.next")
"""

CONFIG = LISTS + """local function mark(ctx,label)
  assert(rex.session.set_block_label{block_id=ctx.block_id,label=label})
end
local seen=""
rex.bind("ctrl+[KeyK]>b",function(ctx,e)
  assert(seen=="first" and e.key=="key_b" and e.text=="b" and e.keybinding=="b")
  assert(e.physical_keybinding=="[KeyB]" and e.type=="key" and e.source=="input")
  assert(e.prefix[1]=="ctrl+[KeyK]" and #e.prefix==1)
  assert(e.action=="press" and e.payload.text==e.text and e.unshifted_codepoint==98)
  assert(ctx.block_id==e.block_id and ctx.session_id==e.session_id and ctx.origin=="key")
  mark(ctx,"Sequence received")
  seen=""
  return true
end)
rex.bind("Control+[keyK]>B",function(ctx,e) seen="first";return false end)
rex.bind("ctrl+[KeyK]>h","client.key_hints.show")
rex.bind("ctrl+[KeyK]>n","client.tab.next")
rex.bind("ctrl+[KeyK]>p","client.tab.previous")
rex.bind("ctrl+[KeyK]>g>g","client.sidebar.toggle")
rex.bind("Control + J",function(ctx,e)
  assert(e.keybinding=="ctrl+j" and e.mods=="ctrl" and e.prefix==nil)
  mark(ctx,"Single received")
  return true
end)
rex.bind("ctrl+W>z","client.key.forward")
rex.bind("ctrl+R","client.mode.enter",{name="outer"})
rex.bind("outer/i","client.mode.enter",{name="inner"})
rex.bind("outer/s","client.sidebar.toggle")
rex.bind("inner/escape","client.sidebar.activity.toggle")
rex.bind("inner/x","client.mode.exit")
rex.unbind("inner/s")
rex.mode("guard",{exclusive=true})
rex.bind("guard/z","client.mode.exit")
rex.bind("ctrl+U","client.mode.enter",{name="guard"})
rex.bind("ctrl+o","client.mode.enter",{name="outer",once=true})
rex.bind("outer/a>b","client.sidebar.toggle")
rex.bind("ctrl+E>g","client.tab.new")
rex.bind("ctrl+e","client.sidebar.toggle")
rex.bind("cmd+K>j","client.sidebar.toggle")
rex.bind("F4","client.sidebar.toggle")
rex.unbind("copy/h", "pane.copy_mode.move")
rex.bind("copy/x", "pane.copy_mode.move", { to = "left" })
rex.bind("copy/z", "pane.copy_mode.move", { select = true, to = "right" })
rex.bind("copy/g>g", "pane.copy_mode.move", { to = "history_top" })
rex.unbind("cmd+t","client.tab.new")"""


def focus_reports(server):
    with endpoint(server) as lab:
        # The real Mac client and the server see the same selection change.
        # Only one report should reach each application.
        collect = r"""
import os, sys, tty
tty.setraw(0)
with open(sys.argv[1], "wb", buffering=0) as log:
    os.write(1, b"\x1b[?1004hREADY")
    while data := os.read(0, 4096):
        log.write(data)
        if b"!" in data:
            os.write(1, b"DONE")
"""
        for name, command in [("left", ["new", "Focus"]), ("right", ["split", "-s", "Focus"])]:
            path = lab.home / name
            created = json.loads(lab(*command, "--json", "--shell=none", "--", sys.executable,
                                     "-c", collect, str(path)))
            pane = created.get("initial_windows", [created])[0]["block_ids"][0]
            for _ in range(60):
                if "READY" in lab("capture", "-b", pane, "--trim"):
                    break
                time.sleep(.01)
            else:
                raise TimeoutError(f"{name} did not enable focus reporting")
        env = dict(lab.env, SAURUS_FOCUS_LAB=lab.address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopFocusReports"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
        assert run.returncode == 0 and "desktopFocusReports() passed" in run.stdout, run.stdout[-1100:]
        actual = tuple((lab.home / name).read_bytes() for name in ("left", "right"))
        assert actual == (b"\x1b[O\x1b[I\x1b[O\x1b[I\x1b[O!", b"\x1b[O\x1b[I!"), actual
        print(f"Pane switches and window activation reported focus exactly once on {Path(server).name}.")


def composition(server):
    """Capture the bytes from a mounted Saurus pane with all Kitty flags enabled."""
    collect = r"""
import os, sys, tty
tty.setraw(0)
with open(sys.argv[1], "wb", buffering=0) as log:
    os.write(1, b"\x1b[?2004h\x1b[=31uREADY")
    tail = b""
    while data := os.read(0, 4096):
        log.write(data)
        tail = (tail + data)[-6:]
        if tail == b"\x1b[201~":
            os.write(1, b"DONE")
"""
    with endpoint(server) as lab:
        path = lab.home / "composed.raw"
        lab("new", "Input", "--shell=none", "--", sys.executable, "-c", collect, str(path))
        env = dict(lab.env, SAURUS_COMPOSITION_LAB=lab.address, SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopComposition"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
        assert run.returncode == 0 and "desktopComposition() passed" in run.stdout, run.stdout[-1400:]
        ordinary = b"\x1b[120;;120u\x1b[120;1:3u"
        expected = ordinary + "è日本語ệ".encode() + ordinary + b"\x1b[200~end\x1b[201~"
        actual = path.read_bytes()
        assert actual == expected, actual
        print(f"Composed input stayed in order between Kitty keys and a paste on {Path(server).name}.")


def list_keys(server):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text(LISTS)
        lab("config", "reload")
        actions = [{"name": "client.list." + name, "title": name} for name in ("next", "previous")]
        config = json.loads(lab("api", "call", "client.keymap", json.dumps({"actions": actions})))
        assert not config.get("diagnostics"), config["diagnostics"]
        assert {(row["mode"], tuple(row["keys"]), row["action"]) for row in config["bindings"]} == {
            ("switcher", ("j",), "client.list.next"),
            ("palette", ("j",), "client.list.previous"),
            ("activity", ("g", "j"), "client.list.next"),
        }
        print(f"{Path(server).name} reported the switcher, palette and Activity bindings.")


def check(server=SAURUS):
    with endpoint(server) as lab:
        (lab.home / "init.lua").write_text(CONFIG)
        lab("config", "reload")
        out = lab.home / "keys.raw"
        lab(
            "new",
            "keys",
            "--shell=none",
            "--",
            sys.executable,
            "-c",
            COLLECT,
            str(out),
            "kitty",
        )
        for _ in range(200):
            if out.exists():
                break
            time.sleep(0.01)
        assert out.exists()
        env = dict(
            lab.env,
            SAURUS_KEY_LAB="1",
            SAURUS_KEY_PUBLIC="1" if server == REX else "0",
            SAURUS_TEST_HELPER=os.fspath(Path(SAURUS).resolve()),
        )
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopKeyCallbacks"],
            env=env,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=60,
        )
        print(run.stdout)
        assert run.returncode == 0 and "desktopKeyCallbacks() passed" in run.stdout
        actual = out.read_bytes()
        assert actual == (b"\x1b[122;;122u\x1b[122;1:2;122u\x1b[122;1:3u"
                          b"\x1b[116;9u\x1b[116;9:3u"), actual
        print(f"One forwarded press, repeat and release reached the terminal on {Path(server).name}.")


def host_shortcuts(server):
    with endpoint(SAURUS) as local, endpoint(server) as remote:
        for lab, name in [(local, "Local"), (remote, "Remote")]:
            script = """local count = 0
rex.action{name="mark_host", title="Mark Host", run=function(ctx)
  count = count + 1
  assert(rex.session.set_block_label{block_id=ctx.block_id,
    label="%s "..ctx.origin.." "..count})
end}
rex.bind("ctrl+j","mark_host")
""" % name
            if lab is local:
                script += r"""
rex.action{name="job_here",title="Run in the active session",run=function(ctx)
  assert(ctx.origin=="key" and ctx.server=="Studio")
  local here=assert(rex.exec({"/bin/sh","-c",'cat "$HOME/identity"'}))
  local there=assert(rex.exec.session({"/bin/sh","-c",[[
    test -t 0 && test -f identity || exit 7
    touch started
    while [ ! -f finish ]; do sleep .02; done
    printf '%s %s' "$(cat identity)" "$DEMO"
  ]]},{block=ctx.block_id,env={DEMO="complete"},timeout=5}))
  assert(here.ok and there.ok)
  assert(rex.session.set_block_label{block_id=ctx.block_id,
    label=here.stdout.." to "..there.output})
end}
rex.bind("ctrl+e>j","job_here")
rex.bind("ctrl+l","com.superlogical.terminal.clear")
rex.bind("ctrl+w","com.superlogical.terminal.write",{data="hello"})
"""
            folder = lab.home / "project folder"
            folder.mkdir()
            (lab.home / "identity").write_text(name)
            (folder / "identity").write_text(name)
            (lab.home / "init.lua").write_text(script)
            lab("config", "reload")
            lab("new", "keys", "-c", str(folder), "--shell=none", "--", "/bin/sh", "-c",
                r"""printf 'old\n%s prompt' "$1"; exec /bin/cat""", "fixture", name)
        local("api", "call", "hosts.put",
              json.dumps({"host": {"label": "Studio", "endpoints": [remote.address]}}))
        project = remote.home / "project folder"
        env = dict(local.env, SAURUS_HOST_KEYS="1", SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()),
                   SAURUS_REMOTE_PROJECT=str(project))
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopHostShortcuts"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
        assert run.returncode == 0 and "desktopHostShortcuts() passed" in run.stdout, run.stdout[-1400:]
        assert not (local.home / "project folder" / "started").exists()
        for lab in (local, remote):
            assert len(json.loads(lab("block", "ls", "--json"))["blocks"]) == 1
        assert local("capture", "-s", "keys", "--trim").strip() == "Local prompt"
        assert not remote("capture", "-s", "keys", "--trim").strip()
        print(f"Shortcuts, terminal edits, palette actions and a session job across tab switches passed with {Path(server).name}.")


def callback_input(server, mode="kitty", *, primary=SAURUS):
    """Check both native callbacks and Rex's public client.key.forward bindings."""
    with endpoint(primary) as local, endpoint(server) as remote:
        for lab in (local, remote):
            config = f'local public = {str(primary == REX).lower()}\n' + """
local function pass(ctx,e)
  assert(ctx.origin=="key" and ctx.block_id==e.block_id)
  if not public then assert(rex.servers()[1]=="Studio") end
  local out=assert(io.open(os.getenv("HOME").."/callbacks","a"))
  local details=""
  if e.keybinding=="alt+b" then
    assert(e.mods=="alt" and e.physical_keybinding=="alt+[KeyB]")
    details=" "..e.text.." ["..e.payload.consumed_mods.."]"
  end
  out:write((ctx.server or "Local").." "..e.keybinding.." "..e.action..details.."\\n")
  out:close()
  if e.keybinding=="cmd+/" and ctx.server then
    -- This call must finish while later keyboard input is held for this pane.
    local view=assert(rex.session.view())
    assert(view.session_id==ctx.session_id)
  end
  if e.keybinding=="b" then
    assert(e.prefix[1]=="ctrl+[KeyK]")
    return
  end
  return false
end
rex.bind("cmd+/",pass)
rex.bind("ctrl+[KeyK]>b",pass)
rex.bind("cmd+.",pass)
rex.bind("alt+b",pass)
rex.bind("ctrl+[KeyK]>alt+shift+[Digit1]","client.key.forward")
rex.bind("ctrl+b",function(ctx,ev)
  if not ctx.server then return false end
  if ev.action=="press" then
    assert(rex.client.perform{action="client.sidebar.toggle"})
  end
  return true
end)
""" if lab is local or primary == REX else """
local function intercept() error("the other host must not see the binding") end
rex.bind("b",intercept)
rex.bind("alt+b",intercept)
rex.bind("cmd+.",intercept)
rex.bind("cmd+/",intercept)
"""
            if primary == REX and lab is local:
                config += """
rex.action{name="toggle_for_studio",title="Toggle sidebar on Studio",run=function(ctx)
  assert(ctx.origin=="key" and ctx.server=="Studio" and rex.servers()[1]=="Studio")
  assert(rex.session.view().session_id==ctx.session_id)
  rex.client.perform{action="client.sidebar.toggle"}
end}
rex.bind("ctrl+j","toggle_for_studio")
"""
            (lab.home / "init.lua").write_text(config)
            lab("config", "reload")
            out = lab.home / "keys.raw"
            lab("new", "keys", "--shell=none", "--", sys.executable, "-c", COLLECT, str(out), mode)
            for _ in range(200):
                if out.exists():
                    break
                time.sleep(.01)
            assert out.exists()
        local("api", "call", "hosts.put",
              json.dumps({"host": {"label": "Studio", "endpoints": [remote.address]}}))
        env = dict(local.env, SAURUS_KEY_FALLBACK=str(remote.home),
                   SAURUS_TEST_HELPER=str(Path(SAURUS).resolve()))
        if primary == REX:
            bind_home(local.home, remote, local)
            env.update(SAURUS_KEYS_REX_LOCAL="1", CFFIXED_USER_HOME=str(local.home),
                       SAURUS_TEST_PEER=remote.address)
        run = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "desktopLuaPassThrough"],
            env=env, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
        assert run.returncode == 0 and "desktopLuaPassThrough() passed" in run.stdout, run.stdout[-1650:]
        keys = ["cmd+/ press", "b press", "b repeat", "cmd+. press",
                "alt+b press b []", "alt+b repeat b []", "alt+b press ∫ [alt]"]
        if primary == REX:
            # Rex advertises functions as client.key.forward. Each server
            # runs its own binding. Only the named action gets the route.
            for lab in (local, remote):
                assert (lab.home / "callbacks").read_text().splitlines() == ["Local " + k for k in keys]
        else:
            assert (local.home / "callbacks").read_text().splitlines() == [
                f"{host} {key}" for host in ["Local", "Studio"] for key in keys]
        for lab in (local, remote):
            actual = (lab.home / "keys.raw").read_bytes()
            if mode == "kitty":
                expected = ("\x1b[47;9u\x1b[47;9:3uπ"
                            "\x1b[98;;98u\x1b[98;1:2;98u\x1b[98;1:3u界"
                            "\x1b[46;9u\x1b[46;9:3usent").encode()
                if lab is local or primary == REX:
                    expected += b"\x1b[98;5u\x1b[98;5:2u\x1b[98;5:3u"
                expected += (b"\x1b[98;3u\x1b[98;3:2u\x1b[98;3:3u"
                             b"\x1b[98;;8747u\x1b[98;1:3u"
                             b"\x1b[49:33;4u\x1b[49;4:3u")
            else:
                expected = "πbb界sent".encode()
                if lab is local or primary == REX:
                    expected += b"\x02\x02"
                expected += "\x1bb\x1bb∫\x1b!".encode()
            assert actual == expected + b"done", (lab is local, actual)
        print(f"Lua pass-through preserved Option, repeats and ordering on {Path(primary).name} "
              f"and remote {Path(server).name} panes ({mode}).")


if __name__ == "__main__":
    focus_reports(SAURUS)
    composition(SAURUS)
    list_keys(SAURUS)
    if os.access(REX, os.X_OK):
        focus_reports(REX)
        composition(REX)
        list_keys(REX)
        check(REX)
    check()
    servers = (SAURUS, REX) if os.access(REX, os.X_OK) else (SAURUS,)
    for server in servers:
        host_shortcuts(server)
        for primary in servers:
            for mode in ("plain", "kitty"):
                callback_input(server, mode, primary=primary)
