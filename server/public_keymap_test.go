package main

import (
	"reflect"
	"testing"
)

func TestPublicKeymapPriorityAndRemovals(t *testing.T) {
	keys := func(key ...string) []any {
		var result []any
		for _, k := range key {
			result = append(result, k)
		}
		return result
	}
	defaults := []any{
		M{"keys": keys("cmd+t"), "action": "client.tab.new"},
		M{"keys": keys("cmd+w"), "action": "client.close"},
		M{"keys": keys("shift+cmd+g"), "action": "client.find.previous"},
		M{"keys": keys("shift+cmd+g"), "action": "pane.go_to_directory"},
	}
	params := M{"defaults": []any{M{"name": desktopDefaultSource, "bindings": defaults}}}
	result := M{
		"actions": []any{M{"name": "files", "kind": "lua"}},
		"config":  M{"instance_id": "instance", "generation": 2, "hash": "x"},
		"modes":   []any{M{"name": "resize", "exclusive": true, "blocked": []any{keys("s")}}},
		"bindings": []any{
			M{"keys": keys("cmd+p", "e"), "source": "init.lua:4", "action": "files", "args": M{"cwd": "here"}},
			M{"keys": keys("cmd+p", "e"), "source": "init.lua:3", "action": "client.key.forward"},
			M{"keys": keys("shift+cmd+g"), "source": desktopDefaultSource, "action": "pane.go_to_directory"},
			M{"keys": keys("cmd+w"), "source": desktopDefaultSource, "action": "client.close"},
		},
	}
	current := publicKeyConfig(result, params)
	want := []M{
		{"op": "remove", "mode": "resize", "keys": keys("s")},
		{"op": "remove", "keys": keys("cmd+t"), "action": "client.tab.new"},
		{"op": "remove", "keys": keys("shift+cmd+g"), "action": "client.find.previous"},
		{"op": "bind", "keys": keys("cmd+p", "e"), "action": "client.key.forward"},
		{"op": "bind", "keys": keys("cmd+p", "e"), "action": "files", "args": M{"cwd": "here"}},
	}
	if !reflect.DeepEqual(current["key_steps"], want) || !flag(obj(obj(current, "modes"), "resize"), "exclusive", false) {
		t.Fatalf("wrong binding order or mode: %v", current)
	}
	obj(result, "config")["generation"] = 3
	if current["key_revision"] == publicKeyConfig(result, params)["key_revision"] {
		t.Fatal("reloaded module left a stale shortcut cache")
	}
	remote := publicKeyConfig(result, M{})
	if remote["key_steps"] != nil || remote["modes"] != nil || obj(remote, "actions")["files"] == nil {
		t.Fatal("a saved host should provide actions without installing its keyboard map")
	}
}
