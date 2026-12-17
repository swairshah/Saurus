package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestSelectRetainedSplitBeforeRestoringDisplay(t *testing.T) {
	control, peer := testSocketPair(t, controlProtocol)
	const sid = "session:project"
	grid := terminalSizeRequest{cols: 91, rows: 32, width: 9, height: 18}
	d := &publicDesktop{
		publicClient: publicConnection(control, ""), orderedWrites: true, previewSession: sid,
		watched: map[string]bool{}, sizes: map[string]terminalSizeRequest{},
		streams: map[string]*terminalStream{}, background: backgroundPanes{},
	}
	d.attached[sid] = true
	var blocks, ids []any
	for _, bid := range []string{"left", "right", "hidden", "unmeasured"} {
		ids = append(ids, bid)
		blocks = append(blocks, M{"block_id": bid, "creator_name": terminal})
		d.watched[bid] = true
		d.streams[bid] = &terminalStream{sid: sid}
		d.sizes[bid] = grid
	}
	delete(d.sizes, "unmeasured")
	delete(d.streams, "right")
	d.background["right"] = backgroundPane{session: sid, paused: true}
	d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": blocks}}}}}
	watch := M{"blocks": ids, "visible_blocks": []any{"left", "right", "unmeasured"},
		"interactive": "left", "prefetch_session_id": sid}
	if !d.liveSelection("saurus.watch", watch, nil) {
		t.Fatal("expected an ordinary focus change before the tab claim")
	}
	watch["take_blocks"] = ids
	if d.liveSelection("saurus.watch", watch, nil) {
		t.Fatal("input could overtake the tab selection")
	}
	handoff, mount, err := d.watch(watch)
	if err != nil || handoff != nil || mount == nil || mount.display == nil || mount.restoringSession("right") != sid {
		t.Fatalf("expected a cancellable restore without blocking on ownership: %v", err)
	}
	defer mount.display.cancel()
	var msg M
	if err := peer.ReadJSON(&msg); err != nil {
		t.Fatal(err)
	}
	args := obj(msg, "payload")
	taken := list(args, "block_ids")
	if msg["method"] != "session.own_block" || args["session_id"] != sid || args["mode"] != "take" ||
		len(taken) != 2 || !slices.Contains(taken, any("left")) || !slices.Contains(taken, any("right")) {
		t.Fatalf("expected the two visible, measured panes in a single claim, got %v", msg)
	}
}

func TestTabClaimDuringSessionRefresh(t *testing.T) {
	control, peer := testSocketPair(t, controlProtocol)
	var responses bytes.Buffer
	d := &publicDesktop{
		publicClient: publicConnection(control, ""), encoder: json.NewEncoder(&responses),
		orderedWrites: true, background: backgroundPanes{}, sizes: map[string]terminalSizeRequest{},
		watched: map[string]bool{},
	}
	blocks := []any{"a", "b", "c"}
	for _, b := range []string{"a", "b", "c"} {
		sid := "session:" + b
		d.attached[sid], d.watched[b] = true, true
		d.background[b] = backgroundPane{session: sid, paused: true}
		d.sizes[b] = terminalSizeRequest{cols: 91, rows: 32, width: 8, height: 16}
		layer := M{"blocks": []any{M{"block_id": b, "creator_name": terminal}}}
		d.views[sid] = M{"windows": []any{M{"layers": []any{layer}}}}
	}
	delete(d.sizes, "c")
	tabs := d.refreshTargets()
	// Snapshot owns these maps until it finishes. The selection must use
	// only the original measured panes, even if the next view is empty.
	d.views, d.sizes, d.attached = nil, nil, nil
	queue := make(chan M, maxControlBatch)
	send := func(method string, payload M, want bool) {
		t.Helper()
		ok, err := tabs.selectTab(d, M{"method": method, "payload": payload}, queue)
		if err != nil || ok != want {
			t.Fatalf("%v %v: handled=%v, err=%v", method, payload, ok, err)
		}
	}
	watch := func(b string) M {
		return M{"blocks": blocks, "visible_blocks": []any{b}, "prefetch_session_id": "session:" + b, "take_blocks": []any{b}}
	}
	send("saurus.watch", watch("c"), false)
	for _, edit := range []M{
		{"visible_blocks": []any{"a", "a"}}, {"take_blocks": []any{"b"}}, {"sizes": M{"a": M{}}},
		{"prefetch_session_id": "session:b"}, {"blocks": []any{"a"}}, {"interactive": "b"},
	} {
		p := watch("a")
		for k, v := range edit {
			p[k] = v
		}
		send("saurus.watch", p, false)
	}
	for _, b := range []string{"a", "b"} {
		send("saurus.prepare_tab", M{"block_id": b}, true)
		send("saurus.watch", watch(b), true)
		var claim M
		if err := peer.ReadJSON(&claim); err != nil {
			t.Fatal(err)
		}
		if claim["method"] != "session.own_block" || list(obj(claim, "payload"), "block_ids")[0] != b ||
			tabs.target(b) != "session:"+b || len(queue) != 1 {
			t.Fatalf("unexpected claim or queued display: %v, %v", claim, len(queue))
		}
		activation := watch(b)
		delete(activation, "take_blocks")
		activation["interactive"] = b
		send("saurus.watch", activation, true)
	}
	if tabs.target("a") != "" || tabs.prepared != "session:b" || len(queue) != 2 {
		t.Fatal("obsolete tab was retained")
	}
	queue <- M{"method": "session.focus_block"}
	send("saurus.watch", watch("a"), false)
	if next := obj(<-queue, "payload"); next["take_blocks"] != nil || next["prefetch_session_id"] != "session:b" {
		t.Fatalf("expected one display without a duplicate claim, got %v", next)
	}
}

func TestReplaceOnlyParkedDisplays(t *testing.T) {
	const sid, bid = "session:second", "block:second"
	block := M{"block_id": bid, "creator_name": terminal}
	view := M{"windows": []any{M{"layers": []any{M{"blocks": []any{block}}}}}}
	grid := terminalSizeRequest{cols: 90, rows: 30, width: 8, height: 18}
	d := &publicDesktop{
		publicClient:  &publicClient{attached: map[string]bool{sid: true}, views: map[string]M{sid: view}},
		orderedWrites: true, sizes: map[string]terminalSizeRequest{bid: grid},
		watched:    map[string]bool{"old": true, bid: true},
		background: backgroundPanes{bid: {session: sid, paused: true}},
	}
	m := &mountBatch{session: "session:first"}
	watch := M{"blocks": []any{bid, "old"}, "visible_blocks": []any{bid}, "prefetch_session_id": sid}
	prepare := M{"block_id": bid}
	if !d.canPrepareParked(prepare) || !d.replacesDisplay(watch, m) {
		t.Fatal("retained session should be able to replace an unfinished display")
	}
	if d.canPrepareParked(M{"block_id": bid, "session_id": m.session}) {
		t.Fatal("prepared the wrong session")
	}
	for _, change := range []M{
		{"interactive": "old"}, {"blocks": []any{bid}}, {"blocks": []any{bid, bid}},
		{"sizes": M{bid: M{"rows": 31}}}, {"prefetch_session_id": m.session},
		{"visible_blocks": []any{"other", bid}}, {"visible_blocks": []any{}},
	} {
		p := fields(watch, "blocks visible_blocks prefetch_session_id")
		for k, v := range change {
			p[k] = v
		}
		if d.replacesDisplay(p, m) {
			t.Errorf("skipped a barrier for %v", change)
		}
	}
	opens := []*terminalOpen{{sid: sid, bid: bid}}
	display := d.displayRestore(sid, opens)
	if display == nil {
		t.Fatal("missing display restore")
	}
	display.cancel()
	for _, o := range []*terminalOpen{{sid: sid, bid: bid, mode: "take"}, {sid: sid, bid: bid, resize: M{}}, {sid: sid, bid: bid, dial: &terminalDial{}}} {
		if d.displayRestore(sid, []*terminalOpen{o}) != nil {
			t.Fatal("queued a state change as display-only")
		}
	}
	for _, change := range []func(){
		func() { block["creator_name"] = "plugin" },
		func() { block["creator_name"] = terminal; d.views[sid] = nil },
		func() { d.views[sid] = view; d.sizes[bid] = terminalSizeRequest{cols: 90, rows: 30} },
		func() { d.sizes[bid] = grid; d.attached[sid] = false },
	} {
		change()
		if d.canPrepareParked(prepare) || d.replacesDisplay(watch, m) || d.displayRestore(sid, opens) != nil {
			t.Fatal("accepted a moved, detached, unmeasured or non-terminal pane")
		}
	}
}

func TestRestoredGridOnlyConfirmsFirstActivation(t *testing.T) {
	grid := terminalSizeRequest{cols: 90, rows: 30, width: 8, height: 18}
	for _, tc := range []struct {
		name, owner string
		cols, width int
		confirmed   bool
	}{
		{"owner", "me", 90, 8, true},
		{"peer", "other", 90, 8, false},
		{"columns", "me", 89, 8, false},
		{"metrics", "me", 90, 9, false},
		{"missing", "", 90, 8, false},
		{"resized", "me", 90, 8, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := &terminalStream{clientID: "me", size: grid, initialGrid: make(chan bool, 1)}
			h := &gridHandoff{old: s, size: grid, clientID: "me"}
			cache := replayCache{stream: s}
			cache.start([]byte("replay"))
			marker := M{"type": "resize", "owner": tc.owner, "cols": tc.cols, "rows": 30,
				"cell_width_px": tc.width, "cell_height_px": 18}
			if err := cache.metadata(encoded(marker), nil); err != nil {
				t.Fatal(err)
			}
			if tc.name == "resized" {
				h.size.rows++
			}
			if h.ownsRestoredGrid() != tc.confirmed {
				t.Fatal("unexpected confirmation")
			}
			// A late marker or a second activation must use a fresh probe.
			if tc.name == "missing" {
				s.initialGrid <- true
			}
			next := &gridHandoff{old: s, size: grid, clientID: "me"}
			if next.ownsRestoredGrid() {
				t.Fatal("reused an earlier activation's ownership")
			}
		})
	}
}

func TestAbandonedDisplayTicket(t *testing.T) {
	t.Setenv("SAURUS_SOCKET", filepath.Join(t.TempDir(), "unused.sock"))
	control, peer := testSocketPair(t, "rex.control.v1")
	r := publicConnection(control, "")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	m := &mountBatch{display: &displayRestore{ctx: ctx, cancel: cancel},
		restoring: []*terminalOpen{{sid: "s", bid: "left"}, {sid: "s", bid: "right"}}}
	done := make(chan error, 1)
	go func() { done <- m.run(r) }()
	var stale []any
	for range m.restoring {
		var req M
		if err := peer.ReadJSON(&req); err != nil || str(req, "method") != "data.connect" {
			t.Fatalf("ticket: %v %v", req, err)
		}
		stale = append(stale, req["id"])
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("display waited for an abandoned ticket")
	}
	for _, id := range stale {
		if _, held := r.restoreReplies.Load(id); held {
			t.Fatal("abandoned reply is still registered")
		}
		if err := peer.WriteJSON(M{"type": "response", "id": id, "payload": M{"ticket": "late"}}); err != nil {
			t.Fatal(err)
		}
	}
	// A normal batch arriving after both stale replies must still match.
	id, err := r.sendControl("", "server.version", M{})
	if err != nil {
		t.Fatal(err)
	}
	if err = peer.WriteJSON(M{"type": "response", "id": id, "payload": M{}}); err != nil {
		t.Fatal(err)
	}
	select {
	case reply := <-r.responses:
		if reply["id"] != id {
			t.Fatal("stale ticket entered control queue", reply)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("missing control reply")
	}
}

func TestCancelDisplayGreeting(t *testing.T) {
	c, peer := testSocketPair(t, dataProtocol)
	dial := &terminalDial{ready: make(chan *websocket.Conn, 1)}
	dial.ready <- c
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() {
		_, err := new(publicClient).greetDisplay(ctx, "s", dial, base64.RawURLEncoding.EncodeToString(make([]byte, 16)))
		done <- err
	}()
	if _, _, err := peer.ReadMessage(); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("accepted an unfinished greeting")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancel blocked on server greeting")
	}
}
