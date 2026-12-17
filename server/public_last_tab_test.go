package main

import "testing"

func TestCloseNewlyEmptySession(t *testing.T) {
	f := setup(t)
	first := f.create()
	f.call("saurus.subscribe", M{})
	sid := str(f.call("session.view", M{}), "session_id")
	cleanup := func(revision any) {
		f.call("saurus.close_empty_session", M{"session_id": sid, "revision": revision})
	}
	revision := func() any { return f.call("session.view", M{"session_id": sid})["revision"] }
	closeWindow := func(id string) {
		f.call("block.close", M{"block_id": id, "keep_session": true})
	}
	cleanup(revision()) // A nonempty session must survive even with a matching revision.
	closeWindow(first)
	old := revision()
	replacement := str(f.call("session.new_window", M{"session_id": sid, "layout": leaf("/bin/cat")}), "block_id")
	cleanup(old)
	closeWindow(replacement)
	cleanup(old) // The new window could have been intentionally closed with Keep Session.
	current := revision()
	if current == old {
		t.Fatal("missing revision change")
	}
	cleanup(current)
	cleanup(current) // Another window may have received the same exit.
	if len(list(f.call("session.list", M{}), "sessions")) != 0 {
		t.Fatal("empty session was not removed")
	}
}

func TestDetachedTerminalSurvivesEmptyWindowCleanup(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.call("saurus.subscribe", M{})
	f.call("session.detach_block", M{"block_id": bid})
	view := f.call("session.view", M{})
	f.call("saurus.close_empty_session", fields(view, "session_id revision"))
	if str(obj(f.call("session.describe_block", M{"block_id": bid}), "block"), "placement") != "detached" {
		t.Fatal("detached job lost")
	}
}

func TestPublicCloseOnlyCoversReviewedBlocks(t *testing.T) {
	const closeEmpty = "saurus.close_empty_session"
	p := M{"session_id": "s", "revision": float64(7)}
	view := M{"session_id": "s", "revision": float64(7)}
	empty := M{"blocks": []any{}}
	if !coversSession(closeEmpty, p, view, empty) || coversSession(closeEmpty, p, view, M{}) ||
		coversSession(closeEmpty, p, M{"session_id": "s", "revision": float64(8)}, empty) {
		t.Fatal("empty session check failed")
	}
	view["windows"] = []any{}
	if !coversSession(closeEmpty, p, view, empty) {
		t.Fatal("explicit empty window list rejected")
	}
	view["windows"] = "invalid"
	if coversSession(closeEmpty, p, view, empty) {
		t.Fatal("malformed window list accepted")
	}
	view["windows"] = []any{M{"window_id": "w"}}
	p["window_id"] = "w"
	p["block_id"] = "a"
	p["last_tab_blocks"] = []any{"a"}
	blocks := M{"blocks": []any{M{"block_id": "a", "window_id": "w", "placement": "placed"}}}
	if !coversSession("block.close", p, view, blocks) || coversSession(closeEmpty, p, view, empty) {
		t.Fatal("last pane check failed")
	}
	p["last_tab_blocks"] = []any{"a", "b"}
	b := M{"block_id": "b", "window_id": "w", "placement": "placed"}
	blocks["blocks"] = append(list(blocks, "blocks"), b)
	if !coversSession("session.close_window", p, view, blocks) || coversSession("block.close", p, view, blocks) {
		t.Fatal("a pane close covered a split")
	}
	for _, key := range []string{"placement", "window_id", "block_id"} {
		was := b[key]
		b[key] = "changed"
		if coversSession("session.close_window", p, view, blocks) {
			t.Fatalf("lost change to %s", key)
		}
		b[key] = was
	}
}

func TestCleanupLeavesHeldWindowUndoable(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.call("saurus.subscribe", M{})
	f.call("block.close", M{"block_id": bid, "keep_session": true, "undoable_for_secs": 30})
	f.call("saurus.close_empty_session", fields(f.call("session.view", M{}), "session_id revision"))
	if str(f.call("client.undo_close", M{}), "block_id") != bid {
		t.Fatal("held terminal did not return")
	}
}

func TestPublicEmptyTransitionRequiresPermanentClose(t *testing.T) {
	blocks := []any{M{"block_id": "a"}, M{"block_id": "b"}}
	window := M{"window_id": "w", "layers": []any{M{"blocks": blocks}}}
	client := &publicClient{views: map[string]M{}, closedIDs: map[string]bool{}}
	d := &publicDesktop{publicClient: client}
	client.views["s"] = M{"windows": []any{window}}
	empty := M{"revision": float64(9)}
	closed := map[string]bool{"w": true, "a": true}
	d.trackEmptySession("s", empty, closed)
	if len(d.emptied) != 0 {
		t.Fatal("window close alone would discard the other client's undo")
	}
	client.closedIDs["b"] = true
	d.trackEmptySession("s", empty, closed)
	if d.emptied["s"] != 9 {
		t.Fatal("missing permanent close during snapshot")
	}
	d.trackEmptySession("s", client.views["s"], closed)
	if len(d.emptied) != 0 {
		t.Fatal("a reopened session must invalidate the cleanup")
	}
}
