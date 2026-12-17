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

func TestKeymapLayerIdentity(t *testing.T) {
	f := setup(t)
	request := M{
		"defaults": []M{{"name": "app", "bindings": []M{
			{"keys": []string{"ctrl+g"}, "action": "a"},
			{"keys": []string{"Ctrl+G"}, "action": "a"},
		}}},
		"overrides": []M{{"name": "settings", "bindings": []M{
			{"keys": []string{"ctrl+g"}, "action": "a"},
			{"keys": []string{"ctrl+g"}, "action": "b"},
			{"keys": []string{"Control+G"}, "action": "a"},
			{"keys": []string{"ctrl+g"}, "action": "a", "args": nil},
			{"keys": []string{"ctrl+g"}, "action": "a", "args": M{}},
			{"keys": []string{"ctrl+g"}, "action": "a", "args": M{"n": 1}},
			{"keys": []string{"ctrl+g"}, "action": "a", "args": M{"n": 1}},
			{"keys": []string{"ctrl+g"}, "action": "a", "args": M{"n": 2}},
		}}},
	}
	result := f.call("client.keymap", request)
	rows := asMaps(result, "bindings")
	if len(rows) != 7 || rows[6]["source"] != "app" || rows[5]["source"] != "settings" ||
		rows[4]["action"] != "b" || rows[3]["args"] != nil || !reflect.DeepEqual(rows[2]["args"], M{}) ||
		num(obj(rows[1], "args"), "n", 0) != 1 || num(obj(rows[0], "args"), "n", 0) != 2 {
		t.Fatal(rows)
	}
	if _, explicit := rows[3]["args"]; !explicit {
		t.Fatal("explicit null argument lost")
	}
	if _, present := rows[5]["args"]; present {
		t.Fatal("absent argument now present")
	}
	warnings := asMaps(result, "diagnostics")
	if len(warnings) != 2 || warnings[0]["source"] != "settings" || warnings[1]["source"] != "settings" {
		t.Fatal(warnings)
	}
}

func TestKeymapConflictDiagnostics(t *testing.T) {
	f := setup(t)
	const source = `rex.mode("tools")
rex.mode("empty")
rex.unbind("empty/j")
rex.bind("tools/a>x", "jump")
rex.bind("tools/a>y", "select")
rex.bind("ctrl+g>n", "next")
rex.bind("ctrl+g>p", "previous")
rex.bind("m", "client.mode.enter", {name="missing"})
rex.bind("a", "client.mode.enter")`
	if err := os.WriteFile(configPath(), []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	result := f.call("client.keymap", M{
		"defaults": []M{{"name": "app", "bindings": []M{
			{"keys": []string{"ctrl+g"}, "action": "go"},
		}}},
		"overrides": []M{{"name": "settings", "bindings": []M{
			{"mode": "tools", "keys": []string{"a"}, "action": "add"},
		}}},
	})
	want := []M{
		{"severity": "warning", "mode": "empty", "source": "init.lua:2", "message": `mode "empty" is declared but nothing is bound in it`},
		{"severity": "warning", "source": "init.lua:8", "action": "client.mode.enter", "key": "m", "message": `mode "missing" is not defined`},
		{"severity": "warning", "source": "init.lua:5", "mode": "tools", "action": "select", "key": "a y", "message": `key sequence "tools/a y" (init.lua:5) cannot start, because "tools/a" is bound to "add" above it (settings)`},
		{"severity": "warning", "source": "app", "action": "go", "key": "ctrl+g", "message": `"ctrl+g" (app) cannot fire, because key sequence "ctrl+g p" is bound above it (init.lua:7)`},
	}
	if got := asMaps(result, "diagnostics"); !reflect.DeepEqual(got, want) {
		t.Fatalf("diagnostics: %v", got)
	}
}

func TestKeymapChecksDeclarationsBeforeDiscardingThem(t *testing.T) {
	f := setup(t)
	const source = `rex.action{name="slot", title="Slot", args={i="integer"}, run=function() end}
rex.bind("a","missing")
rex.bind("b","slot",{i=1})
rex.bind("b","slot",{i="x"})
rex.bind("b","slot",{i="x"})`
	if err := os.WriteFile(configPath(), []byte(source), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	reply := f.call("client.keymap", M{
		"actions": []M{{"name": "client.demo"}},
		"overrides": []M{{"name": "settings", "removals": []M{
			{"keys": []string{"a"}}, {"keys": []string{"x"}},
		}}},
	})
	warnings := asMaps(reply, "diagnostics")
	got := []string{}
	for _, warning := range warnings {
		got = append(got, str(warning, "source")+" "+str(warning, "message"))
	}
	want := []string{
		`init.lua:2 unknown action "missing"`,
		`init.lua:4 arguments for "slot": "i" must be integer, not string`,
		`init.lua:5 arguments for "slot": "i" must be integer, not string`,
		`init.lua:5 "b" is already bound to "slot" at init.lua:4, so the duplicate at init.lua:5 is ignored`,
		`settings nothing is bound to "x"`,
	}
	if !reflect.DeepEqual(got, want) || len(list(reply, "bindings")) != 2 {
		t.Fatal(reply)
	}
}
