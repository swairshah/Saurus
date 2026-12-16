package main

import (
	"os"
	"testing"
)

func TestLuaConfigSubscriptions(t *testing.T) {
	f := setup(t)
	load := func(name string) *Runtime {
		t.Helper()
		if err := os.WriteFile(configPath(), []byte("rex.on('"+name+"', function() end)"), 0600); err != nil {
			t.Fatal(err)
		}
		f.call("server.config_reload", M{})
		return f.d.config
	}
	f.d.Lock()
	f.d.event("window_label_changed", M{"session_id": "s", "window_id": "w", "label": "busy"})
	f.d.Unlock()
	if len(f.d.config.events.queue) != 0 {
		t.Fatal("enqueued an event with no handlers")
	}
	plugin := M{"creator_name": "example.editor", "name": "changed"}
	for _, tc := range []struct {
		listener string
		event    string
		data     M
	}{
		{"window_label_changed", "window_label_changed", nil},
		{"terminal.child_exited", "terminal.child_exited", nil},
		{"com.superlogical.terminal.child_exited", "terminal.child_exited", nil},
		{"block_event", "terminal.child_exited", nil},
		{"block_event", "block_event", plugin},
		{"example.editor.changed", "block_event", plugin},
	} {
		r := load(tc.listener)
		if !r.subscribed(tc.event, tc.data) || r.subscribed("session_view_changed", nil) {
			t.Fatalf("incorrect subscription for %s on %s", tc.listener, tc.event)
		}
		if tc.listener != "window_label_changed" && r.subscribed("window_label_changed", nil) {
			t.Fatal("reload kept a previous handler")
		}
	}
}

func BenchmarkSessionEventNoLuaHandlers(b *testing.B) {
	b.Setenv("SAURUS_HOME", b.TempDir())
	b.Setenv("SAURUS_CONFIG", b.TempDir()+"/init.lua")
	d := newServer()
	if err := d.reload(); err != nil {
		b.Fatal(err)
	}
	defer d.config.cancel()
	d.Lock()
	defer d.Unlock()
	data := M{"session_id": "session:1", "window_id": "window:1", "label": "build"}
	b.ReportAllocs()
	for b.Loop() {
		d.event("window_label_changed", data)
	}
}
