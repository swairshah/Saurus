package main

import (
	"maps"
	"testing"
	"time"
)

func TestNegotiatedCloseArguments(t *testing.T) {
	for _, revision := range []int{31, 32, 33, 41} {
		conn, server := testSocketPair(t, "rex.control.v1")
		r := publicConnection(conn, "")
		r.apiRevision = revision
		for _, method := range []string{"block.close", "session.close_window", "session.destroy"} {
			for _, seconds := range []int{0, 1, 60, 300} {
				params := M{"session_id": "s", "undoable_for_secs": float64(seconds)}
				if method == "block.close" {
					params["block_id"] = "b"
				} else if method == "session.close_window" {
					params["window_id"] = "w"
				}
				before := maps.Clone(params)
				if _, err := r.sendControl("desktop:", method, params); err != nil {
					t.Fatal(err)
				}
				var msg M
				if err := server.ReadJSON(&msg); err != nil {
					t.Fatal(err)
				}
				if !maps.Equal(params, before) {
					t.Fatalf("changed the queued %s request", method)
				}
				if revision < 33 {
					delete(before, "undoable_for_secs")
					before["undoable"] = seconds > 0
				}
				if str(msg, "method") != method || !maps.Equal(obj(msg, "payload"), before) {
					t.Fatalf("revision %d, %s(%d): %v", revision, method, seconds, msg)
				}
			}
		}
	}
	// A malformed duration must not become a permanent close on an old server.
	if _, err := legacyCloseParams("session.destroy", M{"undoable_for_secs": 0.5}); err == nil {
		t.Fatal("accepted a fractional hold")
	}
}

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
	coversSession := func(method string, p, view, inventory M) bool {
		return reviewedClose(method, p, view, inventory) == "session.destroy"
	}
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
	p["last_tab_blocks"] = []any{"a"}
	if reviewedClose("session.close_window", p, view, blocks) != "" ||
		reviewedClose("block.close", p, view, blocks) != "block.close" {
		t.Fatal("a new split should prevent closing its window but allow closing just the reviewed pane")
	}
	p["last_tab_blocks"] = []any{"a", "b"}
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

// A previous close and an intervening remote edit both invalidate the
// cached view. Only the latter should prevent closing the whole session.
func TestPublicLastTabDuringRangeClose(t *testing.T) {
	for _, tc := range []struct {
		name   string
		edited bool
	}{
		{"earlier close", false},
		{"new tab during inspection", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, "")}
			sid, wid, bid := id("session"), id("window"), id("block")
			view := M{"session_id": sid, "windows": []any{M{"window_id": wid}}}
			block := M{"block_id": bid, "window_id": wid, "placement": "placed"}
			d.attached[sid] = true
			d.views[sid] = view
			d.revisions[sid] = true
			done := make(chan error, 1)
			go func() {
				_, err := d.layoutRequest("session.close_window", M{
					"session_id": sid, "window_id": wid, "last_tab_blocks": []any{bid}, "undoable_for_secs": 30,
				})
				done <- err
			}()
			server.SetReadDeadline(time.Now().Add(2 * time.Second))
			read := func() M {
				t.Helper()
				var req M
				if err := server.ReadJSON(&req); err != nil {
					t.Fatal(err)
				}
				return req
			}
			write := func(msg M) {
				t.Helper()
				if err := server.WriteJSON(msg); err != nil {
					t.Fatal(err)
				}
			}
			first, second := read(), read()
			if str(first, "method") != "session.view" || str(second, "method") != "session.list_blocks" {
				t.Fatal("expected a fresh view and inventory", first, second)
			}
			write(M{"type": "response", "id": second["id"], "payload": M{"blocks": []M{block}}})
			if tc.edited {
				write(M{"type": "event", "payload": M{"type": "window_created", "payload": M{
					"session_id": sid, "window_id": id("window"),
				}}})
			}
			write(M{"type": "response", "id": first["id"], "payload": view})
			if tc.edited {
				first, second = read(), read()
				if str(first, "method") != "session.view" || str(second, "method") != "session.list_blocks" {
					t.Fatal("edited view was not rechecked")
				}
				sibling := M{"window_id": id("window"), "block_id": id("block"), "placement": "placed"}
				view["windows"] = append(list(view, "windows"), M{"window_id": sibling["window_id"]})
				write(M{"type": "response", "id": first["id"], "payload": view})
				write(M{"type": "response", "id": second["id"], "payload": M{"blocks": []M{block, sibling}}})
			}
			req := read()
			args := obj(req, "payload")
			if str(args, "session_id") != sid || num(args, "undoable_for_secs", 0) != 30 || args["last_tab_blocks"] != nil {
				t.Fatal("wrong public close arguments", req)
			}
			if tc.edited {
				if str(req, "method") != "session.close_window" || str(args, "window_id") != wid {
					t.Fatal("a concurrent edit must preserve the new window", req)
				}
			} else if str(req, "method") != "session.destroy" {
				t.Fatal("previous changes prevented a final close", req)
			}
			write(M{"type": "response", "id": req["id"], "payload": M{}})
			if err := <-done; err != nil {
				t.Fatal(err)
			}
			if !d.revisions[sid] {
				t.Fatal("lost the pending desktop refresh")
			}
		})
	}
}

func TestReviewedWindowRejectsUnexpectedSplit(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.call("saurus.subscribe", M{})
	view := f.call("session.view", M{})
	sid := str(view, "session_id")
	wid := str(asMaps(view, "windows")[0], "window_id")
	other := str(f.call("session.new_split", M{"anchor_id": bid, "layout": leaf("/bin/cat")}), "block_id")
	params := M{"session_id": sid, "window_id": wid, "last_tab_blocks": []any{bid}}
	if _, err := f.d.call(f.p, "session.close_window", params); err == nil {
		t.Fatal("a reviewed close removed an unexpected split")
	}
	if len(asMaps(f.call("session.list_blocks", M{"session_id": sid}), "blocks")) != 2 {
		t.Fatal("the two original processes should still be running")
	}
	params["last_tab_blocks"] = []any{other, bid}
	f.call("session.close_window", params)
	if len(list(f.call("session.list", M{}), "sessions")) != 0 {
		t.Fatal("reviewing the new split did not allow the close")
	}
}

func TestQueueOnlyAdjacentReviewedWindowCloses(t *testing.T) {
	d := &publicDesktop{publicClient: &publicClient{
		views: map[string]M{
			"s":     {"windows": []any{M{"window_id": "a"}, M{"window_id": "b"}}},
			"other": {"windows": []any{M{"window_id": "c"}}},
		},
		attached: map[string]bool{"s": true, "other": true},
	}}
	p := M{"window_id": "b", "undoable_for_secs": 30, "keep_session": true}
	queue := func(p M, writes map[string]pendingWrite) M {
		_, args := d.queuedTabEdit("session.close_window", p, writes)
		return args
	}
	pending := map[string]pendingWrite{"first": {tab: &tabEdit{method: "session.close_window", source: "s", window: "a"}}}
	for _, writes := range []map[string]pendingWrite{nil, pending} {
		args := queue(p, writes)
		if str(args, "session_id") != "s" || str(args, "window_id") != "b" ||
			args["undoable_for_secs"] != 30 || len(args) != 3 {
			t.Fatal("incorrect window close request", args)
		}
	}
	for _, skip := range []M{
		{"window_id": "c", "undoable_for_secs": 30},
		{"window_id": "a", "session_id": "other", "undoable_for_secs": 30},
		{"window_id": "b", "last_tab_blocks": []any{"pane"}, "undoable_for_secs": 30},
		{"window_id": "gone", "undoable_for_secs": 30},
		{"window_id": "a", "undoable": true},
		{"session_id": "s", "undoable_for_secs": 30},
	} {
		if queue(skip, pending) != nil {
			t.Fatal("close crossed the wrong boundary", skip)
		}
	}
	if canDispatchSelection(pending) || canPassDivider("split", pending) ||
		canPassWrites("client.undo_close", nil, false, pending) || canPassWrites("block.method", nil, true, pending) {
		t.Fatal("a later request passed a pending close")
	}
	if queue(p, map[string]pendingWrite{"resize": {ordered: true}}) != nil {
		t.Fatal("a close passed a pending resize")
	}
}
