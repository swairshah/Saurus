package main

import (
	"encoding/json"
	"testing"
)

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
	expect := func(kind string) {
		t.Helper()
		select {
		case raw := <-f.p.out:
			var packet M
			if err := json.Unmarshal(raw, &packet); err != nil || str(packet, "type") != kind || kind == "" {
				t.Fatalf("expected %q, got %q (%v)", kind, str(packet, "type"), err)
			}
		default:
			if kind != "" {
				t.Fatalf("missing %s", kind)
			}
		}
	}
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
