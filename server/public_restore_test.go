package main

import (
	"path/filepath"
	"testing"
	"time"
)

func TestPendingCloseMatchesOnlyRetiredStreams(t *testing.T) {
	layer := M{"blocks": []any{M{"block_id": "a"}, M{"block_id": "b"}}}
	view := M{"windows": []any{M{"window_id": "w", "layers": []any{layer}}}}
	for _, tc := range []struct {
		event string
		a, b  bool
	}{
		{"session_view_changed", false, false},
		{"block_closed", true, false},
		{"window_closed", true, true},
		{"session_destroyed", true, true},
	} {
		d := &publicDesktop{publicClient: &publicClient{
			views: map[string]M{"s": view}, revisions: map[string]bool{}, closedIDs: map[string]bool{},
			changed: make(chan struct{}, 1),
		}}
		d.event(wireEvent(tc.event, M{"session_id": "s", "window_id": "w", "block_id": "a"}))
		if d.pendingClose("s", "a") != tc.a || d.pendingClose("s", "b") != tc.b ||
			d.pendingClose("other", "c") || len(d.changed) != 1 {
			t.Fatal("incorrect pending close or missing refresh", tc.event, d.closedIDs)
		}
	}
}

// Undo can restore a different pane if a close expired. Never guess its
// creator, or race the cleanup of an existing watch on a coalesced close.
func TestUndoPreparationRequiresMatchingTerminal(t *testing.T) {
	t.Setenv("SAURUS_SOCKET", filepath.Join(t.TempDir(), "unused.sock"))
	for _, tc := range []struct {
		name, sid, bid string
		watched        bool
	}{
		{"session changed", "other", "target", false},
		{"plugin", "s", "plugin", false},
		{"empty session", "s", "", false},
		{"still watched", "s", "target", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			layer := M{"blocks": []any{M{"block_id": "target"}}}
			view := M{"windows": []any{M{"layers": []any{layer}}}}
			d := &publicDesktop{publicClient: &publicClient{views: map[string]M{"s": view}}, watched: map[string]bool{"target": tc.watched}}
			defer d.cancelUpgrade()
			hints := M{"restore_session": "s", "restore_terminals": []any{"target"}}
			d.prepareUndo(hints, M{"session_id": tc.sid, "block_id": tc.bid})
			if d.upgrade != nil || len(d.launches) != 0 {
				t.Fatal("speculative launch for an unconfirmed pane")
			}
		})
	}
}

// Hold all replies after Undo until the layout, ticket and both splits'
// metadata have arrived. A second client can move one split during Undo.
func TestUndoSplitRoundTrips(t *testing.T) {
	t.Setenv("SAURUS_SOCKET", filepath.Join(t.TempDir(), "unused.sock"))
	conn, peer := testSocketPair(t, controlProtocol)
	d := &publicDesktop{publicClient: publicConnection(conn, ""), sessions: []string{"s"}, details: map[string]M{}}
	d.attached["s"] = true
	// The stale watch outlives the layout until AppKit sizes the neighbor.
	d.watched = map[string]bool{"left": true, "right": true}
	d.orderedWrites, d.orderedResizes = true, true
	hints := M{"restore_session": "s", "restore_terminals": []any{"left", "right"}}
	done := make(chan error, 1)
	go func() {
		_, err := d.layoutRequest("client.undo_close", hints)
		if err == nil {
			_, err = d.snapshot(false, nil)
		}
		done <- err
	}()
	peer.SetReadDeadline(time.Now().Add(2 * time.Second))
	var undo M
	if err := peer.ReadJSON(&undo); err != nil {
		t.Fatal(err)
	}
	if str(undo, "method") != "client.undo_close" || len(obj(undo, "payload")) != 0 {
		t.Fatal("sent private hints to the server", undo)
	}
	if err := peer.WriteJSON(M{"type": "response", "id": undo["id"], "payload": M{"session_id": "s", "window_id": "w", "block_id": "right"}}); err != nil {
		t.Fatal(err)
	}
	layer := M{"blocks": []M{{"block_id": "right", "creator_name": terminal}}}
	view := M{"session_id": "s", "windows": []M{{"window_id": "w", "layers": []M{layer}}}}
	expected := map[string]M{"session.view": view, "right:data.connect": {"ticket": "restored"}, "left:data.connect": {"ticket": "moved"}}
	for _, bid := range []string{"left", "right"} {
		expected[bid+":process"] = M{"child": M{"name": "zsh"}}
		expected[bid+":title"] = M{"title": bid}
		expected[bid+":program_status"] = M{}
	}
	var replies []M
	for len(expected) > 0 {
		var req M
		if err := peer.ReadJSON(&req); err != nil {
			t.Fatalf("missing requests %v: %v", expected, err)
		}
		p, key := obj(req, "payload"), str(req, "method")
		if key == "block.method" {
			key = str(p, "method")
		}
		if bid := str(p, "block_id"); bid != "" {
			key = bid + ":" + key
		}
		payload, ok := expected[key]
		if !ok || str(p, "session_id") != "s" {
			t.Fatal("unexpected request", req)
		}
		delete(expected, key)
		replies = append(replies, M{"type": "response", "id": req["id"], "payload": payload})
	}
	for i := len(replies) - 1; i >= 0; i-- {
		if err := peer.WriteJSON(replies[i]); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("unexpected extra round trip")
	}
	defer d.cancelUpgrade()
	if d.launchTicket == nil || str(d.launchTicket.result, "ticket") != "restored" || d.prepared != "right" ||
		str(d.details["right"], "title") != "right" || d.details["left"] != nil {
		t.Fatal("incorrect restored pane or obsolete metadata", d.details, d.prepared)
	}
	d.primeRestoredSplit()
	if d.previews["left"] != nil {
		t.Fatal("used a ticket for a pane missing from the restored window")
	}
	for _, p := range d.previews {
		p.close()
	}
}
