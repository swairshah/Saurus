package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
)

func TestPluginConfigDoesNotLaunchOrRevealValues(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "init.lua")
	script := `rex.plugin{name="notes",program="./counter",args={"plugin-private-demo-arg"},env={TOKEN="plugin-private-demo-env"},settings={value="plugin-private-demo-setting"}}
 rex.plugin{name="off",disabled=true}`
	if e := os.WriteFile(path, []byte(script), 0600); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(filepath.Join(dir, "counter"), []byte("#!/bin/sh\ntouch "+filepath.Join(dir, "unexpected")+"\n"), 0700); e != nil {
		t.Fatal(e)
	}
	report, err := configReport(path)
	if err != nil || strings.Contains(string(encoded(report)), "plugin-private-demo-") {
		t.Fatal(report, err)
	}
	rows := report["plugins"].([]M)
	if len(rows) != 2 || str(rows[0], "source") != "init.lua:1" || str(rows[0], "program") != filepath.Join(dir, "counter") || !flag(rows[1], "disabled", false) {
		t.Fatal(rows)
	}
	if _, err = os.Stat(filepath.Join(dir, "unexpected")); !os.IsNotExist(err) {
		t.Fatal("config check started a plugin")
	}
	for _, item := range []M{
		{"name": "../unsafe", "program": "nothing"},
		{"name": "no-program"},
		{"name": "test", "program": "x", "args": []any{3}},
		{"name": "test", "program": "x", "env": M{"REX_BLOCKSERVER_INFO_FD": "1"}},
		{"name": "test", "program": "x", "disabled": 1},
	} {
		if _, err := parsePlugin(item, dir); err == nil {
			t.Fatalf("accepted %v", item)
		}
	}
}
func TestPluginDiscoveryAndFlags(t *testing.T) {
	a, b := t.TempDir(), t.TempDir()
	for _, file := range []string{"counter", "notes"} {
		if err := os.WriteFile(filepath.Join(a, file), nil, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(a, "readme"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(a, "directory"), 0700); err != nil {
		t.Fatal(err)
	}
	found := discoverPlugins([]string{a, a, b}, map[string]pluginSpec{"notes": {name: "notes", disabled: true}})
	if len(found) != 1 || found["counter"].program != filepath.Join(a, "counter") {
		t.Fatal(found)
	}
	req, err := serverStart(map[string]string{"--block-dir": a + "\x00" + b, "--block-plugin-reload": "true"}, nil)
	if err != nil || !slices.Equal(req.flags, []string{"--block-dir=" + a, "--block-dir=" + b, "--block-plugin-reload=true"}) {
		t.Fatal(req, err)
	}
	if !localMethod("server.plugin_restart") || !localMethod("saurus.plugins") {
		t.Fatal("plugin administration must stay local")
	}
}
func TestPluginSnapshotIsolation(t *testing.T) {
	state := pluginState{Options: M{"start": "secret-options"}, Files: map[string][]byte{"sub/state": []byte("secret-data"), "empty": {}}}
	dir := t.TempDir()
	if err := restoreSnapshot(dir, state.Files); err != nil {
		t.Fatal(err)
	}
	got, err := collectSnapshot(dir)
	if err != nil || !reflect.DeepEqual(got, state.Files) {
		t.Fatal(err, got)
	}
	for _, path := range []string{"../outside", "/absolute", "sub/../../escape", "."} {
		if err := restoreSnapshot(dir, map[string][]byte{path: {}}); err == nil {
			t.Fatal(path)
		}
	}
	if err := os.Symlink("sub/state", filepath.Join(dir, "link")); err != nil {
		t.Fatal(err)
	}
	if _, err = collectSnapshot(dir); err == nil {
		t.Fatal("snapshot followed a symlink")
	}
	b := &Block{Creator: "org.example.counter", plugin: &pluginBlock{saved: state}}
	if strings.Contains(string(encoded(b)), "secret") || strings.Contains(string(encoded(publicBlock(b, true))), "secret") {
		t.Fatal("private snapshot in client response")
	}
}
func TestPluginTransportRestrictions(t *testing.T) {
	for _, info := range []M{
		{"network": "tcp", "addr": "192.0.2.5:23", "base_url": "http://localhost"},
		{"network": "tcp", "addr": "localhost:9999", "base_url": "http://localhost"},
		{"network": "unix", "addr": "relative", "base_url": "http://localhost"},
		{"network": "unix", "addr": "/unused", "base_url": "http://user:password@localhost"},
	} {
		if _, err := pluginDial(context.Background(), info); err == nil {
			t.Fatal(info)
		}
	}
	makeCreator := func(name string) M {
		return M{"name": name, "flavors": []any{M{"name": "test", "flavor": name + ".test"}}}
	}
	for _, rows := range [][]any{{}, {makeCreator(terminal)}, {makeCreator("bad name")}, {makeCreator("org.example"), makeCreator("org.example")}} {
		if _, err := pluginCreators(M{"creators": rows}); err == nil {
			t.Fatal(rows)
		}
	}
}
func TestPluginEventScopes(t *testing.T) {
	f := setup(t)
	c := &pluginConnection{queue: make(chan pluginRequest, 10)}
	b := &Block{ID: "block:test", Creator: "org.example.counter", Session: "session:test", plugin: &pluginBlock{conn: c, api: M{"events": M{"changed": M{}}}}}
	f.d.Lock()
	defer f.d.Unlock()
	f.d.blocks[b.ID] = b
	f.p.attach(b.Session)
	ev := M{"type": "block_event", "payload": M{"creator_name": "spoof", "block_id": b.ID, "name": "changed", "payload": M{"number": 7}}}
	f.d.receivePluginEvent(&pluginConnection{}, ev)
	if len(f.p.out) != 0 {
		t.Fatal("cross-plugin event")
	}
	f.d.receivePluginEvent(c, ev)
	select {
	case raw := <-f.p.out:
		var msg M
		if err := json.Unmarshal(raw, &msg); err != nil {
			t.Fatal(err)
		}
		data := obj(obj(obj(msg, "payload"), "payload"), "event")
		payload := obj(data, "payload")
		if str(data, "type") != "block_event" || str(payload, "creator_name") != b.Creator || num(obj(payload, "payload"), "number", 0) != 7 {
			t.Fatal(msg)
		}
	default:
		t.Fatal("missing event")
	}
	if len(c.queue) != 0 {
		t.Fatal("event echoed to its source")
	}
}
