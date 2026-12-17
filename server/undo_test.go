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
	if hold, err := undoRequest(peer, "one", M{"undoable": true}); err != nil || hold == nil || hold.seconds != 60 {
		t.Fatalf("legacy close should keep the process for one minute: %v, %v", hold, err)
	}
	if hold, err := undoRequest(peer, "one", M{"undoable": true, "undoable_for_secs": float64(0)}); err != nil || hold != nil {
		t.Fatalf("an explicit Off must win: %v, %v", hold, err)
	}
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

func TestUndoSharedTerminalSize(t *testing.T) {
	f := setup(t)
	bid := f.create()
	sid := str(f.call("session.view", M{}), "session_id")
	viewers := []fixture{f}
	for _, name := range []string{"second", "third"} {
		p := &Peer{ID: name, out: make(chan []byte, 100), done: make(chan struct{})}
		f.d.Lock()
		f.d.peers[name] = p
		f.d.Unlock()
		viewers = append(viewers, fixture{t, f.d, p})
	}
	join := func(i int) {
		v := viewers[i]
		v.call("session.attach", M{"session_id": sid})
		v.call("session.own_block", M{"block_ids": []string{bid}, "mode": "request"})
		v.call(terminal+".resize", M{"block_id": bid, "args": M{
			"columns": 90 + i, "rows": 30 + i, "cell_width_px": 8 + i, "cell_height_px": 16 + i,
		}})
	}
	check := func(owner string, grid, requests int) {
		t.Helper()
		size := f.call(terminal+".size", M{"block_id": bid})
		if str(size, "owner") != owner || len(list(size, "desired")) != requests ||
			num(size, "columns", 0) != float64(90+grid) || num(size, "rows", 0) != float64(30+grid) ||
			num(size, "cell_width_px", 0) != float64(8+grid) || num(size, "cell_height_px", 0) != float64(16+grid) {
			t.Fatalf("expected %q with grid %d and %d requests: %v", owner, grid, requests, size)
		}
	}
	for i := range viewers {
		join(i)
	}
	check(f.p.ID, 0, 3)
	viewers[1].call("block.close", M{"block_id": bid, "undoable_for_secs": 20, "keep_session": true})
	viewers[1].call("client.undo_close", M{})
	check("second", 1, 3)
	viewers[1].call("session.disown_block", M{"block_ids": []string{bid}})
	check("", 1, 3)
	// Requests have a different order from attachments after the second
	// viewer detaches and joins again. It must be the last one disconnected.
	viewers[1].call("session.detach", M{"session_id": sid})
	join(0)
	join(1)
	join(2)
	check(f.p.ID, 0, 3)
	f.call("session.destroy", M{"session_id": sid, "undoable_for_secs": 20})
	f.call("client.undo_close", M{})
	f.call("session.attach", M{"session_id": sid})
	check("", 1, 0)
	f.call("session.own_block", M{"block_ids": []string{bid}, "mode": "request"})
	check(f.p.ID, 1, 0)
}
