package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestOpenPaths(t *testing.T) {
	path := filepath.Join(t.TempDir(), "example #2")
	if e := os.WriteFile(path, []byte("ok"), 0600); e != nil {
		t.Fatal(e)
	}
	link, e := openURL(path)
	if e != nil || !strings.HasSuffix(link, "example%20%232") {
		t.Fatal(link, e)
	}
	if v, e := openURL(link); e != nil || v != link {
		t.Fatal(v, e)
	}
	for _, s := range []string{"http://", "https://name:pass@example.invalid/", "file://host/path", "javascript:alert(1)", "mail\nto:example", "/missing-file-for-saurus-test"} {
		if _, e := openURL(s); e == nil {
			t.Fatal(s)
		}
	}
}
func TestOpenClientDuringRecovery(t *testing.T) {
	lost := M{"client_id": "client:old", "info": M{"label": "Studio"}, "connection_state": "lost"}
	active := M{"client_id": "client:new", "info": M{"label": "Studio"}, "connection_state": "connected"}
	for _, query := range []string{"", "Studio"} {
		if got, err := matchClient([]M{lost, active}, query, true); err != nil || got != "client:new" {
			t.Fatal(got, err)
		}
		if _, err := matchClient([]M{lost}, query, true); err == nil {
			t.Fatal("addressed a lost client")
		}
		if got, err := matchClient([]M{lost}, query, false); err != nil || got != "client:old" {
			t.Fatal("lost client became uninspectable", got, err)
		}
	}
}

func TestClientTargets(t *testing.T) {
	f := setup(t)
	key := f.create()
	f.call("saurus.subscribe", M{"label": "First"})
	other := &Peer{ID: "client:" + uuid.NewString(), Label: "Second", gui: true}
	f.d.Lock()
	defer f.d.Unlock()
	f.d.peers[other.ID] = other
	if len(f.d.selectClients("").resolve("").hits) != 2 {
		t.Fatal("ambiguous selector picked a target")
	}
	f.d.blocks[key].Owner = other.ID
	for _, ctx := range []M{{}, {"block_id": key}, {"client_id": "client:gone"}} {
		if len(f.d.selectClients(str(ctx, "client_id")).resolve("").hits) != 2 {
			t.Fatal("pane ownership should not choose a default app", ctx)
		}
	}
	if hits := f.d.selectClients(f.p.ID).resolve("").hits; len(hits) != 1 || hits[0].Client != f.p.ID {
		t.Fatal("ignored caller's client", hits)
	}
	for _, query := range []string{displayID(other.ID, true), "Second", other.ID} {
		hits := f.d.selectClients("").resolve(query).hits
		if len(hits) != 1 || hits[0].Client != other.ID {
			t.Fatal(query, hits)
		}
	}
}
