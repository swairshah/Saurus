package main

import (
	"testing"
	"time"
)

func TestUndoDisconnect(t *testing.T) {
	f := setup(t)
	first := f.create()
	second := str(f.call("session.new_split", M{"anchor_id": first, "layout": leaf("/bin/cat")}), "block_id")
	f.d.Lock()
	sid := f.d.session(first).ID
	f.d.Unlock()
	f.call("session.attach", M{"session_id": sid})
	f.call("saurus.watch", M{"blocks": []string{first}})
	f.call("block.close", M{"session_id": sid, "block_id": first, "undoable_for_secs": 900})
	f.d.Lock()
	defer f.d.Unlock()
	if len(f.d.undo) != 1 || f.d.blocks[first] == nil || !f.d.blocks[first].held || f.p.watch[first] != nil {
		t.Fatal("didn't release observers and keep terminal")
	}
	f.d.releasePeer(f.p)
	if len(f.d.undo) > 0 || f.d.blocks[first] != nil || f.d.blocks[second] == nil {
		t.Fatal("detaching must only end hidden jobs")
	}
}

func TestUndoSessionExpiry(t *testing.T) {
	f := setup(t)
	first := f.create()
	f.call("session.new_split", M{"anchor_id": first, "layout": leaf("/bin/cat")})
	f.d.Lock()
	sid := f.d.session(first).ID
	f.d.Unlock()
	f.call("session.attach", M{"session_id": sid})
	f.call("block.close", M{"session_id": sid, "block_id": first, "undoable_for_secs": 600})
	f.call("session.destroy", M{"session_id": sid, "undoable_for_secs": 1})
	f.d.Lock()
	if len(f.d.undo) != 2 || len(f.d.blocks) != 2 || len(f.d.Sessions) != 0 {
		f.d.Unlock()
		t.Fatal("expected two closes in hidden session")
	}
	f.d.Unlock()
	deadline := time.Now().Add(4 * time.Second)
	for {
		f.d.Lock()
		expired := len(f.d.undo) == 0 && len(f.d.blocks) == 0
		f.d.Unlock()
		if expired {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("hidden session did not expire")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if _, e := f.d.call(f.p, "client.undo_close", M{}); e == nil {
		t.Fatal("expired session reopened")
	}
}

func TestUndoDuration(t *testing.T) {
	peer := &Peer{ID: "client:1", attached: map[string]bool{"one": true}}
	for _, tc := range []struct {
		session string
		n       float64
		seconds int
	}{{"one", -1, 0}, {"one", 1, 1}, {"one", 0, 0}, {"one", 640, 600}, {"other", 75, 0}} {
		hold, e := undoRequest(peer, tc.session, M{"undoable_for_secs": tc.n})
		if e != nil || hold == nil && tc.seconds != 0 || hold != nil && (hold.owner != peer.ID || hold.seconds != tc.seconds) {
			t.Fatalf("hold: %v, %v", hold, e)
		}
	}
	if _, e := undoRequest(peer, "one", M{"undoable_for_secs": 1.5}); e == nil {
		t.Fatal("fractional duration accepted")
	}
}
