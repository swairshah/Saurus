package main

import (
	"encoding/json"
	"testing"
)

func TestUnopenedPaneNotices(t *testing.T) {
	f := setup(t)
	id := f.create()
	f.d.Lock()
	block := f.d.blocks[id]
	sid := block.Session
	f.d.Unlock()
	write := func() {
		f.d.Lock()
		defer f.d.Unlock()
		f.d.output(block, []byte("private text"))
	}
	watch := func(session string, notify bool, blocks ...string) {
		f.call("saurus.watch", M{"blocks": blocks, "prefetch_session_id": session, "notify_paused": notify})
	}
	expectNotice := func() {
		t.Helper()
		select {
		case raw := <-f.p.out:
			var m M
			if json.Unmarshal(raw, &m) != nil || len(m) != 2 ||
				m["type"] != "saurus.background_output" || m["block_id"] != id {
				t.Fatalf("expected only a pane ID, got %s", raw)
			}
		default:
			t.Fatal("missed a new write in an unopened tab")
		}
	}
	watch(sid, false)
	write()
	watch("other", true)
	write()
	watch(sid, true)
	f.terminalFrame("") // Existing output is history.
	write()
	expectNotice()
	watch(sid, true)
	for range 200 {
		write()
	}
	f.terminalFrame("")
	f.d.Lock()
	if block.Owner != "" || len(block.desired) != 0 || block.responders.Load() != 0 || f.p.watch[id] != nil {
		t.Error("output notification must not acquire a terminal")
	}
	f.d.Unlock()
	watch(sid, true, id)
	f.terminalFrame("replay")
	write()
	f.terminalFrame("output")
	watch(sid, true)
	write()
	expectNotice()
	f.call("block.close", M{"block_id": id, "undoable": true})
	write()
	f.terminalFrame("")
	f.d.Lock()
	defer f.d.Unlock()
	if len(f.p.reportedOutput) != 0 {
		t.Error("retained a closed pane")
	}
}

func TestBackgroundWatch(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.d.Lock()
	block := f.d.blocks[bid]
	f.d.Unlock()
	watch := func(selected string) {
		f.call("saurus.watch", M{"blocks": []string{bid}, "prefetch_session_id": selected})
	}
	write := func(n int) {
		f.d.Lock()
		defer f.d.Unlock()
		f.d.output(block, make([]byte, n))
	}
	expect := f.terminalFrame
	watch(block.Session)
	expect("replay")
	write(backgroundOutputLimit)
	expect("output")
	watch("session:other")
	write(backgroundOutputLimit - 1)
	expect("output")
	watch("session:other")
	write(1)
	watch("session:another")
	write(20)
	expect("")
	watch(block.Session)
	watch(block.Session)
	expect("replay")
	expect("")
	write(1)
	expect("output")
	watch("session:other")
	write(backgroundOutputLimit)
	expect("")
	// A client can opt back into continuous delivery for all its panes.
	watch("")
	expect("replay")
	write(backgroundOutputLimit + 1)
	expect("output")
	f.call("saurus.watch", M{"blocks": []string{bid}, "prefetch_session_id": "session:other", "notify_paused": true})
	write(backgroundOutputLimit)
	expect("saurus.background_output")
	write(backgroundOutputLimit)
	expect("")
	watch(block.Session)
	expect("replay")
	watch("session:other")
	write(backgroundOutputLimit)
	f.call("saurus.watch", M{})
	f.d.Lock()
	defer f.d.Unlock()
	if len(f.p.background) != 0 || block.Owner != "" || block.responders.Load() != 0 {
		t.Fatal("paused pane retained after release")
	}
}

func TestDesktopReplyPanes(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.d.Lock()
	b := f.d.blocks[bid]
	f.d.Unlock()
	g := fixture{t, f.d, &Peer{ID: "client:second", Info: M{}, out: make(chan []byte, 100)}}
	check := func(client fixture, visible []string, want int32) {
		t.Helper()
		p := M{"blocks": []string{bid}, "prefetch_session_id": b.Session}
		if visible != nil {
			p["visible_blocks"] = visible
		}
		client.call("saurus.watch", p)
		if n := b.responders.Load(); n != want {
			t.Fatalf("terminal has %d responding views, expected %d", n, want)
		}
	}
	check(f, []string{bid, bid, "unknown"}, 1)
	check(f, []string{bid}, 1)
	check(g, nil, 2) // Older desktop with no per-tab visibility information.
	check(f, []string{}, 1)
	check(g, []string{}, 0)
	check(g, []string{bid}, 1)
	g.call("saurus.watch", M{})
	if n := b.responders.Load(); n != 0 {
		t.Fatalf("closing visible client left %d responding views", n)
	}
}

func TestHiddenProgramReceivesCursorPosition(t *testing.T) {
	f := setup(t)
	// Ask for the cursor after being hidden. Wait for the whole reply
	// before emitting the marker, just like a TUI waiting to lay out text.
	const program = `stty raw -echo; printf ready
dd bs=1 count=1 >/dev/null 2>&1
printf '\033[6n'
reply=$(dd bs=1 count=6 2>/dev/null)
if [ "$reply" = "$(printf '\033[1;6R')" ]; then printf REPLIED; fi
exec /bin/cat`
	bid := str(f.call("session.create", M{"layout": leaf("/bin/sh", "-c", program)}), "block_id")
	f.waitFor(bid, "ready")
	f.call("saurus.watch", M{"blocks": []string{bid}})
	f.call("saurus.watch", M{"blocks": []string{bid}, "prefetch_session_id": "session:other"})
	f.call("block.method", M{"block_id": bid, "method": "write", "args": M{"data": "K"}})
	f.waitFor(bid, "readyREPLIED")
}

// The peer's output queue contains only terminal frames for this fixture.
// Calls finish under the same lock as delivery, so no sleeps are needed.
func (f fixture) terminalFrame(kind string) []byte {
	f.t.Helper()
	select {
	case raw := <-f.p.out:
		var packet struct {
			Type     string
			Data     []byte
			Deferred bool
		}
		if err := json.Unmarshal(raw, &packet); err != nil {
			f.t.Fatal(err)
		}
		if kind == "deferred" {
			if !packet.Deferred {
				f.t.Fatal("missing deferred output flag")
			}
			kind = "output"
		} else if packet.Deferred {
			f.t.Fatal("unexpected deferred output")
		}
		if kind == "" || packet.Type != kind {
			f.t.Fatalf("expected %q, got %q", kind, packet.Type)
		}
		return packet.Data
	default:
		if kind != "" {
			f.t.Fatalf("missing %s", kind)
		}
		return nil
	}
}

func TestDeferredBackground(t *testing.T) {
	f := setup(t)
	id := f.create()
	f.d.Lock()
	b := f.d.blocks[id]
	sid := b.Session
	f.d.Unlock()
	watch := func(selected string) {
		f.call("saurus.watch", M{"blocks": []string{id, id}, "notify_paused": true,
			"defer_background": true, "prefetch_session_id": selected})
	}
	output := func(data []byte) {
		f.d.Lock()
		defer f.d.Unlock()
		f.d.output(b, data)
	}
	watch(sid)
	f.terminalFrame("replay")
	watch("other")
	output(nil)
	f.terminalFrame("")
	// Simulate a partial UTF-8 character and a reused PTY buffer.
	data := []byte("hello \xe7")
	output(data)
	clear(data)
	f.terminalFrame("saurus.background_output")
	watch("third")
	output([]byte("\x95\x8c"))
	f.terminalFrame("")
	watch(sid)
	if data := f.terminalFrame("deferred"); string(data) != "hello 界" {
		t.Fatalf("unexpected incremental update: %q", data)
	}
	watch(sid)
	f.terminalFrame("")
	output([]byte("now live"))
	f.terminalFrame("output")

	watch("other")
	output(make([]byte, backgroundOutputLimit-1))
	f.terminalFrame("saurus.background_output")
	output([]byte("!"))
	watch("third")
	output([]byte("after limit"))
	f.terminalFrame("")
	watch(sid)
	f.terminalFrame("replay")
	f.terminalFrame("")

	watch("other")
	output([]byte("old grid"))
	f.terminalFrame("saurus.background_output")
	for _, cols := range []int{100, 80} {
		f.call("block.method", M{"block_id": id, "method": "resize", "args": M{"cols": cols, "rows": 24}})
	}
	watch(sid)
	f.terminalFrame("replay")
	f.terminalFrame("")
	watch("other")
	output([]byte("discard on eviction"))
	f.terminalFrame("saurus.background_output")
	f.call("saurus.watch", M{})
	watch(sid)
	f.terminalFrame("replay")
	f.terminalFrame("")
}

func TestDeferredBackgroundInputIsPerViewer(t *testing.T) {
	f := setup(t)
	id := str(f.call("session.create", M{"layout": leaf("/bin/sh", "-c", "stty raw -echo; printf READY; exec /bin/cat")}), "block_id")
	f.waitFor(id, "READY")
	g := fixture{t, f.d, &Peer{ID: "client:other", Info: M{}, out: make(chan []byte, 100)}}
	f.d.Lock()
	f.d.peers[g.p.ID] = g.p
	b := f.d.blocks[id]
	f.d.Unlock()
	hidden := M{"blocks": []string{id}, "notify_paused": true, "defer_background": true, "prefetch_session_id": "other"}
	for _, client := range []fixture{f, g} {
		client.call("saurus.watch", hidden)
		client.terminalFrame("replay")
	}
	f.d.Lock()
	f.d.output(b, []byte("before"))
	f.d.Unlock()
	f.terminalFrame("saurus.background_output")
	g.terminalFrame("saurus.background_output")
	f.call("block.method", M{"block_id": id, "method": "write", "args": M{"data": "X"}})
	f.waitFor(id, "READYX")
	if string(f.terminalFrame("deferred")) != "before" || string(f.terminalFrame("output")) != "X" {
		t.Fatal("writer did not receive deferred bytes before its echo")
	}
	g.terminalFrame("")
	for _, client := range []fixture{f, g} {
		client.call("saurus.watch", M{"blocks": []string{id}})
	}
	if string(g.terminalFrame("deferred")) != "beforeX" {
		t.Fatal("second viewer did not retain both writes")
	}
	f.terminalFrame("")
	g.terminalFrame("")
}
