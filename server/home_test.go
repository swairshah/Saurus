package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestQueuedHostChangesAreIdempotent(t *testing.T) {
	id := hostID("Desk")
	old := M{"id": id, "label": "Desk", "updated_at": "earlier", "endpoints": []any{"unix:///tmp/desk"}}
	now := M{"id": id, "label": "Build", "endpoints": []any{"unix:///tmp/desk"}}
	c := homeCache{ID: "home", Snapshot: []M{old}}
	c.hold(id, now)
	c.hold(id, now)
	if len(c.Pending) != 1 || !sameHost(c.Pending[0].Before, old) {
		t.Fatal(c.Pending)
	}
	path := filepath.Join(t.TempDir(), "cache")
	if err := c.save(path); err != nil {
		t.Fatal(err)
	}
	d := &homeDirectory{}
	if err := d.cache.load(path); err != nil {
		t.Fatal(err)
	}
	d.merge(nil)
	if len(d.rows) != 1 || d.rows[0].Held || str(d.rows[0].Record, "updated_at") != "earlier" || str(d.rows[0].Record, "label") != "Build" {
		t.Fatal(d.rows)
	}
	if _, ok := d.cache.Pending[0].After["updated_at"]; ok {
		t.Fatal("display mutated pending record")
	}
	c.hold(id, nil)
	if len(c.Pending) != 1 || c.Pending[0].After != nil {
		t.Fatal(c)
	}
	c.hold(id, old)
	if len(c.Pending) != 0 {
		t.Fatal("undoing a queued edit must cancel it")
	}
	c.Snapshot = nil
	c.hold(id, now)
	c.hold(id, nil)
	if len(c.Pending) != 0 {
		t.Fatal("removal of an unsent host must cancel its creation")
	}
	if err := os.WriteFile(path, []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := c.load(path); err == nil {
		t.Fatal("accepted a corrupt queue")
	}
}

func TestHomeLockAndEndpointPreferences(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("SAURUS_HOME", dir)
	t.Setenv(homeVariable, "")
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	release, err := homeLock(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if again, err := homeLock(ctx); err == nil {
		again()
		t.Fatal("overlapping updates")
	}
	h := M{"id": hostID("A"), "endpoints": []any{"ssh://a", "ssh://b", "ssh://c"}}
	p := preferencePath(h)
	if err = writeUnit(p, []byte("ssh://other")); err != nil {
		t.Fatal(err)
	}
	if preferredEndpoints(h)[0] != "ssh://a" {
		t.Fatal("preferred an unknown address")
	}
	if err = writeUnit(p, []byte("ssh://b")); err != nil {
		t.Fatal(err)
	}
	if preferredEndpoints(h)[0] != "ssh://b" || hostAddresses(h)[0] != "ssh://a" {
		t.Fatal("mutated the stored order")
	}
	h["endpoints"] = []any{"ssh://c", "ssh://b"}
	if preferredEndpoints(h)[0] != "ssh://c" {
		t.Fatal("a changed list reused a stale preference")
	}
	if _, err = hostTimeout(map[string]string{"--timeout": "-3s"}); err == nil {
		t.Fatal("invalid timeout")
	}
	if _, err = specifiedHome("https://name:password@home", ""); err == nil {
		t.Fatal("accepted embedded credentials")
	}
}

func TestDirectoryIdentitySurvivesDisabledRestore(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("SAURUS_HOME", dir)
	const expected = "4470cae4-befd-445c-96f5-eca2ff039854"
	if err := writeUnit(filepath.Join(dir, "state.json"), encoded(M{"host_id": expected})); err != nil {
		t.Fatal(err)
	}
	d := &Server{}
	d.opts.noRestore = true
	if err := d.persistentHostID(); err != nil || d.HostID != expected {
		t.Fatal(err, d.HostID)
	}
	if err := os.Remove(filepath.Join(dir, "state.json")); err != nil {
		t.Fatal(err)
	}
	d = &Server{}
	if err := d.persistentHostID(); err != nil || d.HostID != expected {
		t.Fatal(err, d.HostID)
	}
	if err := writeUnit(filepath.Join(dir, "host-id"), []byte("invalid")); err != nil {
		t.Fatal(err)
	}
	if d.persistentHostID() == nil {
		t.Fatal("corrupt host identity silently changed")
	}
}
