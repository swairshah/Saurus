"""Exercise public key bindings, layers and action dispatch on isolated servers."""

import json
import os
import subprocess

from compare import endpoint, REX, SAURUS
from reverse import bridge

CONFIG = """rex.action{name="z",title="Z",run=function() return "z" end}
rex.action{name="a",title="A",category="Work",repeats=true,run=function() end}
rex.bind("cmd+j","z")
rex.bind("cmd+j","a")
rex.bind("ctrl+b>c","z")
rex.bind("ctrl+b>d",function()return true end)
rex.bind("ctrl+g",function()return false end)
rex.mode("resize",{exclusive=true})
rex.bind("resize/right","pane.resize",{direction="right"})
rex.unbind("resize/left")
rex.unbind("cmd+k")
"""


LATE_DECLARATIONS = """
local function check()
  local fn=function() end
  local rejected={
    function() rex.bind("ctrl+k","client.tab.new") end,
    function() rex.bind("resize/j",fn) end,
    function() rex.unbind{mode="resize"} end,
    function() rex.mode("other") end,
    function() rex.bindings() end,
    function() rex.modes() end,
    function() rex.set("resume.defaults",false) end,
    function() rex.host{label="other",endpoint="unix:///tmp/unused"} end,
    function() rex.action{name="later",title="Later",run=fn} end,
    function() rex.on("window_created",fn) end,
  }
  for i,call in ipairs(rejected) do assert(not pcall(call), "unexpected runtime change "..i) end
  rex.bind("g",fn)
  assert(rex.unbind("g",fn)==1)
end
"""


def live_callbacks(server):
    """A key's callback list is fixed for one dispatch, its public binding for one load."""
    with endpoint(server) as lab:
        lab("new", "callbacks", "--shell=none", "--", "/bin/cat")
        (lab.home / "init.lua").write_text(LATE_DECLARATIONS + """
local calls=""
local function add(s) calls=calls..s end
rex.bind("d","client.tab.new")
local stored=rex.bindings()[1]
rex.bind("b",function() add("original ") return true end)
rex.bind("b",function(ctx)
  assert(ctx.session_id and ctx.block_id)
  assert(rex.args==nil and rex.session_id==nil and rex.block_id==nil and rex.client_id==nil)
  add("clear ")
  assert(rex.unbind("b")==2)
  rex.bind("b",function()
    assert(not pcall(rex.client.queue,"client.tab.new"))
    add("replacement ")
    return true
  end)
  return false
end)
rex.action{name="check",title="Check",run=function()
  check()
  assert(rex.unbind("d")==0)
  assert(not pcall(rex.unbind,stored))
  return calls
end}
""")
        lab("config", "reload")
        with bridge([SAURUS, "-S", lab.address, "--autostart=false"], lab.env, raw=True) as (send, _):
            sid = send("session.list")["sessions"][0]["session_id"]
            send("session.attach", session_id=sid)
            baseline = send("client.keymap", server_actions="configured")
            for action in ("press", "repeat"):
                assert send("client.key", session_id=sid,
                            key=dict(key="key_b", action=action, text="b"))["handled"]
            assert send("client.action", action="check")["result"] == "clear original replacement "
            assert send("client.keymap", server_actions="configured") == baseline
        script = LATE_DECLARATIONS + """
rex.bind("ctrl+k","client.tab.new")
rex.mode("other")
rex.after(.01,function() check(); print("timer checked") end)
"""
        cmd = [server, "-S", lab.address, "--autostart=false", "do", "-e", script]
        output = subprocess.run(cmd, env=lab.env, cwd=lab.home, capture_output=True, timeout=8)
        assert output.returncode == 0 and output.stdout.strip() == b"timer checked", output
        print(os.path.basename(server), "passed callback replacement, queue and declaration checks.")


def forwarded_callbacks(server):
    """Removing a named action must not unregister a Lua function with the same key."""
    source = """local function consume(_, ev)
  return ev.keybinding == "ctrl+g" or (ev.keybinding == "x" and ev.prefix[1] == "ctrl+p")
end
rex.bind("ctrl+g", consume)
rex.bind("ctrl+g", "client.key.forward")
rex.unbind("ctrl+g", "client.key.forward")
rex.bind("ctrl+p>x", consume, {unused=1})
rex.bind("ctrl+p>x", function() return false end, {unused=2})
rex.unbind("ctrl+p>x", "client.key.forward")
rex.bind("ctrl+r", consume)
rex.unbind("ctrl+r", consume)
"""
    with endpoint(server) as lab:
        sid = json.loads(lab("new", "callbacks", "--json", "--shell=none", "--", "/bin/cat"))["session_id"]
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env, raw=True) as (send, _):
            send("session.attach", session_id=sid)
            for client in (False, True):
                (lab.home / "init.lua").write_text("" if client else source)
                send("server.config_reload")
                if client:
                    installed = send("client.set_script", scripts=[dict(name="keys.lua", source=source)])
                    assert installed == {"bindings": ["ctrl+g"]}, installed
                rows = send("client.keymap", server_actions="none")["bindings"]
                assert [r["keys"] for r in rows] == [["ctrl+p", "x"], ["ctrl+g"]], rows
                assert all("args" not in r and r["action"] == "client.key.forward" for r in rows)
                for key, prefix in [("g", []), ("x", ["ctrl+p"])]:
                    payload = dict(key="key_" + key, action="press")
                    if not prefix:
                        payload["mods"] = "ctrl"
                    assert send("client.key", session_id=sid, key=payload, prefix=prefix)["handled"]
    print(os.path.basename(server), "preserved Lua callbacks across targeted forwarding removals.")


def client_scripts(server):
    """A failed replacement leaves the connection's last good key script active."""
    source = """
local function check()
  for _,k in ipairs({"io","os","package","require","load","loadfile","loadstring","dofile",
      "module","debug","coroutine","channel","newproxy","print","collectgarbage","_printregs"}) do
    assert(_G[k]==nil,k)
  end
  assert(rex.exec==nil and rex.ui==nil and rex.plugin==nil)
  assert(rex.args==nil and rex.session_id==nil and rex.block_id==nil and rex.client_id==nil)
  assert(math.floor(1.5)==1 and string.upper(table.concat({"a","b"}))=="AB")
  assert(rex.json.decode('{"ok":true}').ok)
end
check()
rex.bind("ctrl+g", function(ctx)
  assert(ctx.session_id and ctx.block_id)
  check()
  return true
end)
"""
    with endpoint(server) as lab:
        lab("new", "client-keys", "--shell=none", "--", "/bin/cat")
        cli = [SAURUS, "-S", lab.address, "--autostart=false"]
        with bridge(cli, lab.env, raw=True) as (send, _):
            sid = send("session.list")["sessions"][0]["session_id"]
            send("session.attach", session_id=sid)
            result = send("client.set_script", scripts=[dict(name="keys.lua", source=source)])
            assert result["bindings"] == ["ctrl+g"], result
            for invalid in ['error("broken")', 'rex.bind("n",']:
                token = send.start("client.set_script", scripts=[dict(name="bad.lua", source=invalid)])
                error = send.finish(token, error="bad_request")
                assert error["message"].startswith("client script request: bad.lua: "), error
                key = dict(key="key_g", mods="ctrl", action="press")
                assert send("client.key", session_id=sid, key=key)["handled"]
            send("client.set_script", scripts=[])
            assert not send("client.key", session_id=sid, key=key)["handled"]
    print(os.path.basename(server), "passed client script libraries and failed replacements.")


def action_shape(value):
    """Compare the presence of help text, allowing different wording."""
    if isinstance(value, list):
        return [action_shape(v) for v in value]
    if isinstance(value, dict):
        return {k: bool(v.strip()) if k == "description" else action_shape(v)
                for k, v in value.items()}
    return value


def compare(server):
    with endpoint(server) as test:
        cli = [SAURUS, "-S", test.address, "--autostart=false"]

        def call(*args):
            return subprocess.check_output(
                [*cli, *args], env=test.env, cwd=test.home, timeout=7
            )

        created = json.loads(
            call("new", "lab", "--shell=none", "--json", "--", "/bin/cat")
        )
        sid = created["session_id"]
        (test.home / "init.lua").write_text(CONFIG)
        call("config", "reload")
        with bridge(cli, test.env) as (send, _):
            send("saurus.subscribe", label="Keys")
            blocks = [a for a in send("client.keymap")["actions"] if a["kind"] == "block"]
            assert len(blocks) == 27
            assert [a["title"] for a in blocks if "title" in a] == [
                "Clear Terminal", "Reset Terminal"
            ]
            for action in blocks:
                assert action["description"].strip()
            base = send("client.keymap", server_actions="configured")
            assert base["config"]["exists"] and len(base["config"]["hash"]) == 64
            assert base["config"]["generation"] >= 2
            assert [r["name"] for r in base["actions"]] == ["z", "a"]
            assert [r["action"] for r in base["bindings"][:3]] == [
                "pane.resize",
                "client.key.forward",
                "client.key.forward",
            ]
            assert base["bindings"][1]["keys"] == ["ctrl+g"]
            assert base["bindings"][3]["keys"] == ["ctrl+b", "c"]
            assert base["modes"] == [
                {"name": "resize", "exclusive": True, "blocked": [["left"]]}
            ]
            assert base["diagnostics"][0]["key"] == "cmd+k"

            defaults = [
                {
                    "name": "factory",
                    "bindings": [
                        {"keys": ["cmd+j"], "action": "one"},
                        {"keys": ["cmd+k"], "action": "two"},
                    ],
                }
            ]
            overrides = [
                {
                    "name": "custom",
                    "bindings": [{"keys": ["cmd+shift+p"], "action": "unknown"}],
                }
            ]
            m = send(
                "client.keymap",
                defaults=defaults,
                actions=[{"name": "one"}, {"name": "two"}],
                overrides=overrides,
                server_actions="none",
            )
            assert not m.get("actions")
            assert m["bindings"][0]["keys"] == ["shift+cmd+p"]
            assert m["bindings"][-1]["action"] == "one"
            assert all(r["action"] != "two" for r in m["bindings"])
            assert [x["action"] for x in m["diagnostics"]] == ["pane.resize", "unknown"]
            assert m["config"]["hash"] == base["config"]["hash"]
            for params in (
                dict(defaults=defaults, overrides=defaults),
                dict(bindings=[]),
                dict(defaults=[{"name": "bad:name"}]),
            ):
                send.finish(send.start("client.keymap", **params), error="bad_request")
            clients = send("client.list", kinds=["app"])["clients"]
            client = next(
                c["client_id"] for c in clients if c["info"].get("label") == "Keys"
            )
            info = send("client.inspect", client_id=client)
            assert [x["name"] for x in info["actions"]] == ["one", "two"]
            send.finish(
                send.start("client.perform", client_id=client, action="missing"),
                error="not_supported",
            )
            send.finish(
                send.start("client.action", action="missing"), error="not_found"
            )
            send.finish(
                send.start(
                    "client.action",
                    action="com.superlogical.terminal.clear",
                    session_id=sid,
                    args={"x": 1},
                ),
                error="bad_request",
            )
            assert (
                send(
                    "client.action",
                    action="com.superlogical.terminal.size",
                    session_id=sid,
                )["result"]["columns"]
                > 0
            )
            assert send(
                "client.key",
                session_id=sid,
                key={"key": "key_d", "action": "press"},
                prefix=["ctrl+b"],
            )["handled"]
            assert not send(
                "client.key",
                session_id=sid,
                key={"key": "key_g", "mods": "ctrl", "action": "press"},
            )["handled"]
            send.finish(
                send.start(
                    "client.key",
                    session_id=sid,
                    key={"key": "key_d", "action": "press"},
                    prefix=["bad-key-99"],
                ),
                error="bad_request",
            )
            source = """rex.bind("ctrl+b>d", function(ctx, ev)
                assert(ev.type=="key" and ev.source=="input" and ev.prefix[1]=="ctrl+b")
                assert(ev.key=="key_d" and ev.payload.key=="key_d" and ev.physical_keybinding=="[KeyD]")
                assert(ctx.block_id==ev.block_id)
                return false
            end)"""
            send("client.set_script", scripts=[dict(name="hooks", source=source)])
            assert send(
                "client.key",
                session_id=sid,
                key={"key": "key_d", "action": "press"},
                prefix=["ctrl+b"],
            )["handled"]
            assert send("client.action", action="z")["result"] == "z"
            # The logical character may differ from the physical key location.
            cases = [
                ("ctrl+x", "key_y", "ctrl", "x", "ctrl+x", "ctrl+[KeyY]"),
                ("ctrl+[KeyY]", "key_y", "ctrl", "x", "ctrl+x", "ctrl+[KeyY]"),
                ("cmd+/", "slash", "super", "/", "cmd+/", "cmd+[Slash]"),
                ("cmd+1", "digit_1", "super", "1", "cmd+1", "cmd+[Digit1]"),
                (
                    "shift+left",
                    "arrow_left",
                    "shift",
                    "",
                    "shift+left",
                    "shift+[ArrowLeft]",
                ),
                ("cmd+pageup", "page_up", "super", "", "cmd+pageup", "cmd+[PageUp]"),
                (
                    "alt+shift+u",
                    "key_u",
                    "shift+alt",
                    "u",
                    "alt+shift+u",
                    "alt+shift+[KeyU]",
                ),
                ("ctrl+z", "key_z", "ctrl", "", "ctrl+z", "ctrl+[KeyZ]"),
                ("escape", "escape", "", "", "esc", "[Escape]"),
            ]
            for binding, code, mods, base_char, logical, physical in cases:
                source = f"""rex.bind("{binding}",function(ctx, e)
                    assert(e.keybinding=="{logical}" and e.physical_keybinding=="{physical}")
                    return true
                end)"""
                send(
                    "client.set_script", scripts=[dict(name="keyboard", source=source)]
                )
                key = dict(
                    key=code,
                    mods=mods,
                    unshifted_codepoint=ord(base_char) if base_char else 0,
                    action="press",
                )
                assert send("client.key", session_id=sid, key=key)["handled"], binding
            print(
                os.path.basename(server), "passed nine logical and physical key checks."
            )
            handlers = """local order = ""
rex.bind("Control+B",function(ctx,e)
  assert(e.prefix==nil and e.physical_keybinding=="ctrl+[KeyB]")
  assert(e.payload.key=="key_b" and e.action=="repeat" and order=="321")
  return true
end)
rex.bind("Ctrl+[keyb]",function() order=order.."1" end)
rex.bind("CTRL+b",function() order=order.."2" return false end)
rex.bind("ctrl+[KeyB]",function() order=order.."3" return false end)
assert(#rex.bindings{key="Control+B"}==2)
rex.bind("Control + X > Shift + 5",function(ctx,e)
  assert(#e.prefix==1 and e.prefix[1]=="ctrl+x" and e.keybinding=="shift+5")
  assert(e.text=="%" and e.consumed_mods=="shift")
  return true
end)
rex.bind("ctrl++", "a")
rex.bind("ctrl+>>g","a")
rex.bind("opt+[digit1]", "a")
rex.bind("command+page_up","a")
rex.bind("F12","a")
rex.bind("f12","a")
rex.bind("super+k","a")
assert(rex.unbind("cmd+K")==1)
rex.bind("foo","a")
rex.bind("[BadPosition]","a")
rex.bind("ctrl+alt","a")
rex.bind("a>>b","a")"""
            extra = send(
                "client.set_script", scripts=[dict(name="advanced", source=handlers)]
            )
            assert sorted(extra["bindings"]) == ["ctrl+[KeyB]", "ctrl+b"], extra
            assert len(extra["diagnostics"]) == 4, extra
            assert send(
                "client.key",
                session_id=sid,
                key=dict(key="key_b", action="repeat", mods="ctrl"),
            )["handled"]
            assert send(
                "client.key",
                session_id=sid,
                prefix=["Control+X"],
                key=dict(
                    key="digit_5",
                    action="press",
                    mods="shift",
                    text="%",
                    consumed_mods="shift",
                    unshifted_codepoint=53,
                ),
            )["handled"]
            layer = send("client.keymap", server_actions="none")
            rows = [b for b in layer["bindings"] if b["source"].startswith("advanced:")]
            assert [b["keys"] for b in rows] == [
                ["f12"],
                ["cmd+pageup"],
                ["alt+[Digit1]"],
                ["ctrl+>", "g"],
                ["ctrl++"],
                ["ctrl+x", "shift+5"],
                ["ctrl+[KeyB]"],
                ["ctrl+b"],
            ], rows
            print(
                os.path.basename(server),
                "passed ordered callbacks, aliases, key sequences and diagnostics.",
            )
            print(
                os.path.basename(server),
                "passed public keymap, layered shortcuts, diagnostics, modes and dispatch.",
            )
            for obj in (base, m):
                obj.pop("config")
            return base, m, rows, extra, action_shape(blocks)


if __name__ == "__main__":
    forwarded_callbacks(SAURUS)
    client_scripts(SAURUS)
    live_callbacks(SAURUS)
    local = compare(SAURUS)
    if os.access(REX, os.X_OK):
        forwarded_callbacks(REX)
        client_scripts(REX)
        live_callbacks(REX)
        reference = compare(REX)
        assert reference == local, (reference, local)
        print("Keymaps, diagnostics and all 27 block action schemas match across servers.")
