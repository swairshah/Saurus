package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestForegroundIsLiveAndTransient(t *testing.T) {
	f := setup(t)
	id := f.create()
	now := time.Now()
	f.d.scanForeground(now)
	f.d.scanForeground(now.Add(4 * time.Second))
	f.d.Lock()
	b := f.d.blocks[id]
	idle := b.Foreground
	count := b.processGeneration
	snapshot := encoded(f.d.snapshot())
	f.d.Unlock()
	if idle == nil || idle.PID <= 1 || idle.Name != "cat" || count != 1 {
		t.Fatalf("silent foreground program: %#v (%d changes)", idle, count)
	}
	if !bytes.Contains(snapshot, []byte(`"live_programs":true`)) || !bytes.Contains(snapshot, []byte(`"foreground":{`)) {
		t.Fatal("desktop missed current foreground")
	}
	if err := f.d.save(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(stateDir(), "state.json"))
	if err != nil || bytes.Contains(data, []byte(`"foreground":`)) {
		t.Fatalf("ephemeral program persisted: %v", err)
	}
}

func TestForegroundNames(t *testing.T) {
	for _, p := range []M{
		{"pid": 42, "name": "2.1.347", "path": "/bin/claude/versions/2.1.347"},
		{"pid": float64(42), "name": "2.1.347", "path": "/bin/2.1.347", "invoked_path": "/tools/claude"},
	} {
		got := programIdentity(M{"foreground": p})
		if got.PID != 42 || got.Executable != "claude" {
			t.Fatalf("%#v", got)
		}
	}
	plain := []byte(`{"type":"response","id":"other","payload":{"title":"icon-probe:123"}}`)
	if !bytes.Equal(legacyIconReply(plain), plain) {
		t.Fatal("rewrote unrelated response")
	}
}
