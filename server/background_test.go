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
	watch("session:other")
	write(backgroundOutputLimit)
	f.call("saurus.watch", M{})
	f.d.Lock()
	defer f.d.Unlock()
	if len(f.p.background) != 0 || block.Owner != "" || block.viewers.Load() != 0 {
		t.Fatal("paused pane retained after release")
	}
}
