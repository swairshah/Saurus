package main

import (
	"os"
	"reflect"
	"testing"
)

func TestShortcutRemovalDoesNotEraseLuaCallbacks(t *testing.T) {
	const script = `local function first(_, ev)
  assert(ev.keybinding == "ctrl+g" or ev.keybinding == "x")
  return true
end
rex.bind("ctrl+g", first)
rex.bind("ctrl+g", "client.key.forward")
rex.unbind("ctrl+g", "client.key.forward")
rex.bind("ctrl+p>x", first, {unused=1})
rex.bind("ctrl+p>x", function() return false end, {unused=2})
rex.unbind("ctrl+p>x", "client.key.forward")
rex.bind("ctrl+k", first)
rex.unbind("ctrl+k", first)
rex.bind("ctrl+r", first)
rex.unbind("ctrl+r")`
	for _, source := range []string{"config", "client"} {
		t.Run(source, func(t *testing.T) {
			f := setup(t)
			f.create()
			sid := f.d.Active
			f.call("session.attach", M{"session_id": sid})
			if source == "client" {
				r := f.call("client.set_script", M{"scripts": []M{{"name": "keys.lua", "source": script}}})
				if !reflect.DeepEqual(r["bindings"], []any{"ctrl+g"}) {
					t.Errorf("client keys: %v", r)
				}
			} else {
				if err := os.WriteFile(configPath(), []byte(script), 0600); err != nil {
					t.Fatal(err)
				}
				f.call("server.config_reload", M{})
			}
			keys := f.call("client.keymap", M{"server_actions": "none"})
			rows := asMaps(keys, "bindings")
			if len(rows) != 2 || !reflect.DeepEqual(rows[0]["keys"], []any{"ctrl+p", "x"}) ||
				!reflect.DeepEqual(rows[1]["keys"], []any{"ctrl+g"}) {
				t.Errorf("expected both forwarding rows: %v", keys)
			}
			for _, row := range rows {
				if row["args"] != nil || row["action"] != "client.key.forward" {
					t.Errorf("unexpected forwarding row: %v", row)
				}
			}
			for _, k := range []string{"g", "x", "k", "r"} {
				key := M{"key": "key_" + k, "mods": "ctrl", "action": "press"}
				input := M{"key": key, "session_id": sid}
				if k == "x" {
					delete(key, "mods")
					input["prefix"] = []string{"ctrl+p"}
				}
				if r := f.call("client.key", input); r["handled"] != (k == "g" || k == "x") {
					t.Errorf("key %s: %v", k, r)
				}
			}
		})
	}
}

func TestDuplicateForwardKeepsRoutedHandler(t *testing.T) {
	f := setup(t)
	const script = `rex.bind("ctrl+k", function() return true end)
rex.bind("ctrl+k", "client.key.forward")
rex.bind("cmd+k", "client.key.forward")
rex.bind("cmd+k", function() return true end)`
	if err := os.WriteFile(configPath(), []byte(script), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	block := f.create()
	result := f.call("client.keymap", M{"server_actions": "none"})
	rows := asMaps(result, "bindings")
	if len(rows) != 2 || rows[0]["source"] != "init.lua:3" || rows[1]["source"] != "init.lua:1" ||
		len(asMaps(result, "diagnostics")) != 2 {
		t.Fatal(result)
	}
	for _, k := range []string{"ctrl+k", "cmd+k"} {
		out := f.call("client.action", M{"origin": "key", "action": "__key_" + k, "block_id": block, "args": M{"keybinding": k}})
		if out["result"] != true {
			t.Fatal(out)
		}
	}
}
