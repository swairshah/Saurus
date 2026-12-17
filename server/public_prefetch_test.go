package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestReadAheadOutputNotice(t *testing.T) {
	client, server := testSocketPair(t, dataProtocol)
	dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
	dial.ready <- client
	p := &prefetchedPane{bid: "hidden", sid: "work", dial: dial, stop: make(chan struct{})}
	var out bytes.Buffer
	d := &publicDesktop{
		publicClient: &publicClient{}, packets: make(chan streamPacket, 8),
		noticeSession: p.sid, notifyPaused: true, encoder: json.NewEncoder(&out),
	}
	d.keepPreview(p)
	done := make(chan struct{})
	go func() {
		defer close(done)
		d.readAhead(p, base64.RawURLEncoding.EncodeToString(make([]byte, 16)))
	}()
	if _, _, err := server.ReadMessage(); err != nil {
		t.Fatal(err)
	}
	write := func(data []byte) {
		t.Helper()
		if err := server.WriteMessage(websocket.BinaryMessage, data); err != nil {
			t.Fatal(err)
		}
	}
	welcome := make([]byte, 32)
	welcome[0], welcome[24] = 0x81, 42
	write(welcome)
	write(append([]byte("GHOSTSNP\x01\x00\x06"), make([]byte, 9)...))
	write([]byte("\x1b_rex1;42;{\"type\":\"resize\",\"cols\":80,\"rows\":24}\x1b\\"))
	write([]byte("first"))
	write([]byte("second"))
	server.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("read-ahead did not finish")
	}
	if d.previewBytes.Load() != 0 {
		t.Fatal("closed preview still holds memory")
	}
	if len(d.packets) != 1 || (<-d.packets).unseen != p {
		t.Fatal("expected one notice for two writes")
	}
	check := func() {
		t.Helper()
		if err := d.notePreviewOutput(p); err != nil {
			t.Fatal(err)
		}
	}
	check()
	var notice M
	if json.Unmarshal(out.Bytes(), &notice) != nil || len(notice) != 2 ||
		notice["type"] != "saurus.background_output" || notice["block_id"] != p.bid {
		t.Fatalf("wrong notice %s", out.Bytes())
	}
	out.Reset()
	d.notifyPaused = false
	check()
	d.notifyPaused = true
	d.noticeSession = "elsewhere"
	check()
	d.noticeSession = p.sid
	d.previews[p.bid] = &prefetchedPane{sid: p.sid, bid: p.bid}
	check()
	delete(d.previews, p.bid)
	check()
	if out.Len() != 0 {
		t.Fatal("superseded, disabled or promoted preview emitted a late notice")
	}
}

func TestDesktopParkedViewsRestoreOnlyVisibleSplit(t *testing.T) {
	const sid = "session:one"
	left, _ := testSocketPair(t, dataProtocol)
	right, _ := testSocketPair(t, dataProtocol)
	other, _ := testSocketPair(t, dataProtocol)
	split := []any{M{"block_id": "left"}, M{"block_id": "right"}}
	windows := []any{
		M{"window_id": "w1", "layers": []any{M{"blocks": split}}},
		M{"window_id": "w2", "layers": []any{M{"blocks": []any{M{"block_id": "other"}}}}},
	}
	d := publicDesktop{
		publicClient: &publicClient{views: map[string]M{sid: {"windows": windows}}},
		streams: map[string]*terminalStream{
			"left": {sid: sid, c: left}, "right": {sid: sid, c: right}, "other": {sid: sid, c: other},
		},
	}
	watch := func(selected string, visible []any) *mountBatch {
		t.Helper()
		h, m, err := d.watch(M{"prefetch_session_id": selected, "visible_blocks": visible,
			"blocks": []any{"left", "right", "other"}})
		if err != nil || h != nil {
			t.Fatalf("unexpected handoff %v or watch error %v", h, err)
		}
		return m
	}
	if watch("session:two", []any{}) != nil || len(d.streams) != 0 || len(d.background) != 3 {
		t.Fatal("switch left old data streams active or released their ownership")
	}
	if watch(sid, []any{}) != nil || len(d.background) != 3 {
		t.Fatal("started restoring views before the desktop identified its visible panes")
	}
	m := watch(sid, []any{"left", "right"})
	if m == nil || len(m.restoring) != 2 || m.restoringSession("left") != sid ||
		m.restoringSession("right") != sid || !d.background["other"].paused {
		t.Fatal("hidden tab delayed the selected split")
	}
	for _, o := range m.restoring {
		if o.mode != "" || o.resize != nil {
			t.Fatal("returning to a retained tab must not reclaim or resize the grid")
		}
	}
}

func TestCompletedPreviewOpeningTransfer(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	dial := &terminalDial{cancel: cancel}
	p := &prefetchedPane{request: "waiting", dial: dial, stop: make(chan struct{})}
	o := &terminalOpen{}
	if p.takeOpening(o) != nil || o.dial != dial || p.dial != nil {
		t.Fatal("failed to transfer pending upgrade")
	}
	p.close()
	if ctx.Err() != nil {
		t.Fatal("retiring the preview cancelled the mount's dial")
	}
	p = &prefetchedPane{stop: make(chan struct{})}
	claim := p.takeOpening(o)
	p.close()
	select {
	case stream := <-claim:
		if stream != nil {
			t.Fatal("unexpected stream after failed greeting")
		}
	default:
		t.Fatal("failed greeting left the mount waiting")
	}
}

func TestPreviewHistoryWithAndWithoutArea(t *testing.T) {
	for _, tc := range []struct {
		name, content string
		want          bool
	}{
		{"single cell", "界", false},
		{"empty cell", "", false},
		{"finished shell", "界\r\n\x1b[32mDONE>\x1b[0m\r\n", true},
		{"last permitted row", strings.Repeat("\r\n", maxCompletionRows-1), true},
		{"blank scrollback", strings.Repeat("\r\n", maxCompletionRows), false},
		{"oversized", strings.Repeat("x", previewProbeLimit) + "\r\n", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			page := M{"content": tc.content, "eof": true, "total": float64(len(tc.content))}
			if shortPreviewHistory(M{"payload": page}) != tc.want {
				t.Fatal("incorrect history decision")
			}
		})
	}
}

func TestCompletedPreviewDefersLargeAndUnknownHistories(t *testing.T) {
	for _, result := range []M{
		{"payload": M{"content": " "}},
		{"payload": M{"content": "a\r\n", "total": 300.0, "id": 1}},
		{"payload": M{"content": "a\r\n", "total": 9.0, "eof": true}},
		{"payload": M{"content": "a\r\n", "total": 3.0, "eof": true, "id": 1}},
		{"error": M{"code": "unsupported"}},
		{"error": M{"code": "bad_request", "message": "no such block"}},
	} {
		for _, historyFirst := range []bool{true, false} {
			const check, ticket = prefetchPrefix + "1", prefetchPrefix + "2"
			p := &prefetchedPane{resume: true, history: check, request: ticket, stop: make(chan struct{})}
			d := publicDesktop{previews: map[string]*prefetchedPane{"job": p}}
			if historyFirst {
				d.prefetchReply(check, result)
			}
			d.prefetchReply(ticket, M{"payload": M{"ticket": "pending"}})
			if !historyFirst {
				d.prefetchReply(check, result)
			}
			if !p.closed || p.ticket != "" || p.request != "" || p.history != "" {
				t.Fatalf("used a speculative ticket for %v, history first=%v", result, historyFirst)
			}
		}
	}
}

func TestCompletedSessionPrefetch(t *testing.T) {
	const sid, bid = "elsewhere", "background"
	view := M{"windows": []any{M{"layers": []any{M{"blocks": []any{M{"block_id": bid}}}}}}}
	d := &publicDesktop{
		publicClient: &publicClient{views: map[string]M{sid: view}},
		details:      map[string]M{},
		background:   backgroundPanes{bid: {session: sid}},
		sizes:        map[string]terminalSizeRequest{bid: {cols: 80, rows: 24}},
	}
	working, done := M{"state": "working"}, M{"state": "done"}
	d.noteCompletion(bid, done)
	if d.completedPane != "" {
		t.Fatal("warmed a finished job on initial connect")
	}
	d.details[bid] = working
	d.noteCompletion(bid, done)
	if d.completedSession("main") != "" {
		t.Fatal("opened another stream while the original was live")
	}
	d.background.pause(bid, backgroundOutputLimit)
	if d.completedSession("main") != sid {
		t.Fatal("lost completion arriving before the last burst")
	}
	d.completedAt = time.Now().Add(-time.Minute)
	if d.completedSession("main") != "" {
		t.Fatal("unrelated later output reopened a completed job")
	}
	d.noteCompletion(bid, M{"state": "idle"})
	if d.completedSession("main") != sid {
		t.Fatal("missed idle after working")
	}
	d.details[bid] = done
	another := M{"state": "done", "work_started": "new"}
	d.completedPane = ""
	d.noteCompletion(bid, another)
	if d.completedSession("main") != sid {
		t.Fatal("missed another job finishing between desktop refreshes")
	}
	d.details[bid] = another
	d.completedAt = time.Now().Add(-time.Minute)
	d.noteCompletion(bid, another)
	if d.completedSession("main") != "" {
		t.Fatal("a repeated report triggered another preview")
	}
	cleared := M{"work_started": "new"}
	d.noteCompletion(bid, cleared)
	if d.completedSession("main") != "" {
		t.Fatal("clearing an acknowledged job restarted the preview")
	}
	d.details[bid] = cleared
	d.noteCompletion(bid, M{"work_started": "later"})
	if d.completedSession("main") != sid {
		t.Fatal("lost completion cleared before the desktop refresh")
	}
	d.noteCompletion(bid, working)
	if d.completedSession("main") != "" {
		t.Fatal("kept buffering after work restarted")
	}
	d.details[bid] = working
	d.noteCompletion(bid, done)
	delete(d.views, sid)
	if d.completedSession("main") != "" || d.completedPane != "" {
		t.Fatal("reused a preview in a missing or moved session")
	}
}

func TestCompletedPreviewStopsOnRenewedTraffic(t *testing.T) {
	p := &prefetchedPane{resume: true, frame: []byte("frame")}
	if err := p.feed(make([]byte, backgroundOutputLimit), false, nil); err != nil {
		t.Fatal(err)
	}
	if p.feed([]byte("more"), false, nil) == nil || p.ready() {
		t.Fatal("a hidden job kept streaming after another burst")
	}
}

func TestReadAheadBufferBudget(t *testing.T) {
	var d publicDesktop
	// Simulate other panes already using all but 64 bytes of this window's
	// replay budget. The slice length alone would undercount both buffers.
	const baseline = maxPreviewBytes - 64
	d.previewBytes.Store(baseline)
	preview := func(id string, capacity int) *prefetchedPane {
		t.Helper()
		p := &prefetchedPane{bid: id, stop: make(chan struct{})}
		d.keepPreview(p)
		if err := p.capture(make([]byte, 1, capacity)); err != nil {
			t.Fatal(err)
		}
		return p
	}
	first := preview("one", 32)
	if !first.ready() || d.previewBytes.Load() != baseline+32 {
		t.Fatal("snapshot backing storage was not counted")
	}
	if err := first.feed([]byte("first"), false, nil); err != nil {
		t.Fatal(err)
	}
	if d.previewBytes.Load() != baseline+32+int64(cap(first.output)) {
		t.Fatal("live bytes were not charged to the same budget")
	}
	second := preview("two", 32)
	if second.ready() || second.closed || second.reserved != 0 {
		t.Fatal("full budget should allow monitoring without caching history")
	}
	if err := first.feed(make([]byte, 64), false, nil); err == nil || first.ready() {
		t.Fatal("accepted output beyond the shared limit")
	}
	first.close()
	first.close()
	second.close()
	if d.previewBytes.Load() != baseline {
		t.Fatal("closing must release retained memory exactly once")
	}
	third := preview("three", 64)
	if !third.ready() || d.previewBytes.Load() != maxPreviewBytes {
		t.Fatal("freed memory was not available for the next preview")
	}
	third.close()
}

func TestPrefetchedPaneBoundary(t *testing.T) {
	source := newScreen(80, 24)
	defer source.free()
	source.write([]byte("prompt>"))
	frame := source.render(3)
	if frame == nil {
		t.Skip("requires libghostty")
	}
	for _, text := range []string{"rain 界", "\x1b[48;2;12;13;14mwrapped", "\x1b]2;title\x07ready", "\x1b[?1049h\x1b[Htable"} {
		for split := 0; split <= len(text); split++ {
			s := &terminalStream{}
			var d publicDesktop
			p := &prefetchedPane{stream: s}
			d.keepPreview(p)
			if err := p.capture(frame); err != nil {
				t.Fatal(err)
			}
			var output []byte
			emit := func(_ bool, b []byte) error { output = append(output, b...); return nil }
			if err := p.feed([]byte(text[:split]), false, emit); err != nil || len(output) != 0 {
				t.Fatalf("emitted hidden output at %d: %v", split, err)
			}
			size := terminalSizeRequest{cols: 80, rows: 24}
			stream, replay, _ := p.activate(size, "client")
			if stream != s || !bytes.Equal(replay, replayAtResize(frame, []byte(text[:split]), size)) || p.frame != nil || p.output != nil {
				t.Fatalf("lost preselection state at split %d in %q", split, text)
			}
			if d.previewBytes.Load() != 0 {
				t.Fatal("live terminal still charged to read-ahead budget")
			}
			if err := p.feed([]byte(text[split:]), false, emit); err != nil || string(output) != text[split:] {
				t.Fatalf("lost live stream at split %d in %q: %q %v", split, text, output, err)
			}
			if again, _, _ := p.activate(size, "client"); again != nil {
				t.Fatal("reused the same snapshot twice")
			}
		}
	}
}

func TestPrefetchedPaneFallback(t *testing.T) {
	emit := func(bool, []byte) error { t.Fatal("sent hidden terminal output"); return nil }
	p := &prefetchedPane{frame: []byte("frame")}
	if p.feed(make([]byte, maxReplayOutput+1), false, emit) == nil || p.ready() {
		t.Fatal("unbounded output")
	}
	p = &prefetchedPane{frame: []byte("frame")}
	if err := p.feed([]byte(`{"type":"resize","cols":80,"rows":24}`), true, emit); err != nil {
		t.Fatal(err)
	}
	if p.feed([]byte(`{"type":"resize","cols":100,"rows":24}`), true, emit) == nil || p.ready() {
		t.Fatal("reused text across a remote resize")
	}
	src := newScreen(80, 24)
	defer src.free()
	src.write([]byte("shell>"))
	frame := src.render(3)
	if frame == nil {
		t.Skip("requires libghostty")
	}
	size := terminalSizeRequest{cols: 60, rows: 20}
	s := &terminalStream{}
	p = &prefetchedPane{frame: frame, stream: s, output: []byte("ls")}
	if stream, replay, alt := p.activate(size, "client"); stream != s || alt || !bytes.Contains(replay, []byte("shell>ls")) {
		t.Fatal("shell text did not reflow")
	}
	p = &prefetchedPane{frame: frame, stream: s, output: []byte("\x1b[?1049h\x1b[Htable")}
	if stream, replay, alt := p.activate(size, "client"); stream != nil || replay != nil || !alt {
		t.Fatal("used a full-screen snapshot with mismatched grids")
	}
}

func TestPrefetchScopeAndCancellation(t *testing.T) {
	conn, peer := testSocketPair(t, "rex.control.v1")
	d := &publicDesktop{publicClient: publicConnection(conn, ""), streams: map[string]*terminalStream{"visible": {}}}
	var panes []any
	panes = append(panes, M{"block_id": "visible", "creator_name": terminal}, M{"block_id": "plugin", "creator_name": "other"})
	for range maxPrefetchedPanes + 2 {
		panes = append(panes, M{"block_id": id("block"), "creator_name": terminal})
	}
	sid := id("session")
	d.attached[sid] = true
	d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": panes}}}}}
	if err := d.prefetch(sid); err != nil {
		t.Fatal(err)
	}
	if len(d.previews) != maxPrefetchedPanes || d.previews["visible"] != nil || d.previews["plugin"] != nil {
		t.Fatal("wrong preview set")
	}
	var stale string
	for range maxPrefetchedPanes {
		var req M
		if err := peer.ReadJSON(&req); err != nil {
			t.Fatal(err)
		}
		stale = str(req, "id")
		args := obj(req, "payload")
		if str(req, "method") != "data.connect" || str(args, "session_id") != sid || d.previews[str(args, "block_id")].request != stale {
			t.Fatalf("unexpected request: %v", req)
		}
	}
	var stopped []*prefetchedPane
	for _, p := range d.previews {
		stopped = append(stopped, p)
	}
	if err := d.prefetch(""); err != nil {
		t.Fatal(err)
	}
	if len(d.previews) != 0 || !d.prefetchReply(stale, M{"payload": M{"ticket": "expired"}}) {
		t.Fatal("late ticket not drained")
	}
	for _, p := range stopped {
		select {
		case <-p.stop:
		default:
			t.Fatal("did not retire a pending terminal")
		}
	}
}

func TestPrefetchedFullScreenHandoff(t *testing.T) {
	src := newScreen(80, 24)
	defer src.free()
	src.write([]byte("shell>\x1b[?1049h\x1b[Heditor"))
	frame := src.render(3)
	if frame == nil {
		t.Skip("requires libghostty")
	}
	p := &prefetchedPane{frame: frame, stream: &terminalStream{}}
	size := terminalSizeRequest{cols: 80, rows: 24}
	var output, replay []byte
	emit := func(reset bool, data []byte) error {
		if reset {
			if replay != nil {
				t.Fatal("duplicated a prefetched replay")
			}
			replay = data
		} else {
			output = append(output, data...)
		}
		return nil
	}
	resize := func(owner string, cols int) {
		t.Helper()
		m := M{"type": "resize", "owner": owner, "cols": cols, "rows": 24}
		if err := p.feed(encoded(m), true, emit); err != nil {
			t.Fatal(err)
		}
	}
	write := func(text string) {
		t.Helper()
		src.write([]byte(text))
		if err := p.feed([]byte(text), false, emit); err != nil {
			t.Fatal(err)
		}
	}
	resize("remote", 80)
	write("-pre")
	stream, initial, alt := p.activate(size, "local")
	if stream == nil || !alt || !stream.aligned.Load() || !bytes.Contains(initial, []byte("editor-pre")) {
		t.Fatal("lost the prefetched terminal")
	}
	write("-live")
	src.resize(65, 24)
	resize("remote", 65)
	candidate := stream.candidate.Load()
	if candidate == nil || stream.aligned.Load() {
		t.Fatal("promoted stream dropped its resize marker")
	}
	write("\x1b[6;65HXY")
	src.resize(80, 24)
	resize("local", 80)
	if !bytes.Equal(replay, replaySnapshot(src.render(3), size)) || len(candidate.applied) != 1 || !<-candidate.applied {
		t.Fatal("missing preselection output or incorrect wrap at column 65")
	}
	write("!")
	if !stream.aligned.Load() || string(output) != "-live\x1b[6;65HXY!" {
		t.Fatalf("unexpected output after promotion: %q", output)
	}
}

func TestStartupDisplayScope(t *testing.T) {
	for _, scenario := range []string{"selected", "other tab", "minimized", "restoring other session", "wrong ticket", "zoomed away", "hidden tile", "float above zoom", "plugin"} {
		t.Run(scenario, func(t *testing.T) {
			sid, bid, wid := id("session"), id("block"), id("window")
			b := M{"block_id": bid, "creator_name": terminal}
			layer := M{"blocks": []any{b}}
			window := M{"window_id": wid, "layers": []any{layer}}
			view := M{"session_id": sid, "active_window_id": wid, "windows": []any{window}}
			ticket := M{"session_id": sid, "block_id": bid, "ticket": "one-use", "subprotocol": dataProtocol, "data_ref_id": "terminal"}
			reply := M{"selected_session": M{"session": M{"session_id": sid}, "view": view}, "data_tickets": []any{ticket}}
			d := publicDesktop{publicClient: &publicClient{active: sid}}
			preferred := wid
			switch scenario {
			case "other tab":
				preferred = id("window")
			case "minimized":
				layer["state"] = "minimized"
			case "restoring other session":
				d.active = id("session")
			case "wrong ticket":
				ticket["block_id"] = id("block")
			case "zoomed away":
				window["zoomed_block_id"] = id("block")
				layer["blocks"] = []any{b, M{"block_id": window["zoomed_block_id"]}}
			case "hidden tile":
				layer["kind"] = "tiled"
				window["tiled_zoomed_block_id"] = id("block")
			case "float above zoom":
				layer["kind"] = "floating"
				window["tiled_zoomed_block_id"] = id("block")
				window["zoomed_block_id"] = window["tiled_zoomed_block_id"]
			case "plugin":
				b["creator_name"] = "other"
			}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			dial := &terminalDial{cancel: cancel, ready: make(chan *websocket.Conn), err: context.Canceled}
			d.prepareStartup(reply, preferred, dial)
			if scenario != "selected" && scenario != "float above zoom" {
				if ctx.Err() == nil || len(d.previews) != 0 {
					t.Fatal("unrelated pane acquired the startup connection")
				}
				return
			}
			p := d.previews[bid]
			if len(d.previews) != 1 || p == nil || ctx.Err() != nil || p.sid != sid {
				t.Fatal("missing startup preview")
			}
			p.expireStartup()
			close(dial.ready)
			if ctx.Err() == nil || p.ready() {
				t.Fatal("abandoned startup socket survived expiry")
			}
		})
	}
}

func TestStartupTicketsForSiblingTabs(t *testing.T) {
	const sid = "selected"
	d := &publicDesktop{previews: map[string]*prefetchedPane{"visible": {}}}
	ticket := func(session, block string, lifetime float64) M {
		return M{"session_id": session, "block_id": block, "ticket": "one-use", "data_ref_id": "terminal",
			"subprotocol": dataProtocol, "expires_in_ms": lifetime}
	}
	entries := []any{ticket(sid, "visible", 60000), ticket("other", "wrong", 60000),
		ticket(sid, "short", 1000), ticket(sid, "hidden", 60000)}
	reply := M{"data_tickets": entries}
	d.rememberStartupTabs(sid, reply)
	got := d.takeStartupTabs(sid)
	if len(got) != 1 || got["hidden"] == nil || d.takeStartupTabs(sid) != nil {
		t.Fatal("expected only the hidden pane's ticket, exactly once")
	}
	d.rememberStartupTabs(sid, reply)
	if d.takeStartupTabs("other") != nil || d.takeStartupTabs(sid) != nil {
		t.Fatal("changed sessions without discarding startup tickets")
	}
	d.rememberStartupTabs(sid, reply)
	d.startupTabs.expires = time.Now().Add(-time.Second)
	if d.takeStartupTabs(sid) != nil {
		t.Fatal("stale tickets survived the startup interval")
	}
	for range maxPrefetchedPanes + 1 {
		entries = append(entries, ticket(sid, id("block"), 60000))
	}
	d.rememberStartupTabs(sid, M{"data_tickets": entries})
	if len(d.takeStartupTabs(sid)) != maxPrefetchedPanes {
		t.Fatal("startup exceeded the read-ahead limit")
	}
	queued := &prefetchedPane{startup: got["hidden"]}
	if queued.takeOpening(&terminalOpen{}) != nil {
		t.Fatal("tried to transfer a greeting before a dial slot was available")
	}
}

func TestStartupExpiryLeavesClaimedDisplayAlive(t *testing.T) {
	for _, live := range []bool{true, false} {
		p := &prefetchedPane{live: live, stop: make(chan struct{})}
		if !live {
			p.takeOpening(&terminalOpen{})
		}
		p.expireStartup()
		if p.closed {
			t.Fatal("startup deadline closed a mounted or transferring pane")
		}
		p.close()
	}
}
