package main

import (
	"crypto/sha256"
	"encoding/base64"
	"maps"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestDesktopSelectionAnchoring(t *testing.T) {
	b := &Block{ID: "pane", Session: "work", Creator: terminal,
		Cols: 12, Rows: 3, ghost: newScreen(12, 3), vt: vt.NewEmulator(12, 3)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := func(text string) {
		b.ghost.write([]byte(text))
		_, _ = b.vt.Write([]byte(text))
	}
	write("abcde\r\nfghij\r\nklmno\r\npqrst\r\nuvwxyz\r\n")
	b.scrollViewport(-1)
	top := b.viewportTop()
	d := &Server{blocks: map[string]*Block{b.ID: b}}
	peer := &Peer{gui: true, watch: maps.Clone(d.blocks)}
	point := func(x, y float64) M { return M{"x": x, "y": y} }
	digest := func(s string) string {
		hash := sha256.Sum256([]byte(s))
		return base64.StdEncoding.EncodeToString(hash[:])
	}
	base := M{"session_id": "work", "block_id": "pane", "columns": 12.0, "rows": 3.0,
		"alternate": false, "kind": "selection", "rectangle": true, "sha256": digest("bcd\nghi\nlmn\nqrs"),
		"from": point(1, -3), "to": point(3, 0)}
	expect := func(changes M, want bool) {
		t.Helper()
		p := maps.Clone(base)
		maps.Copy(p, changes)
		before := d.seq
		d.desktopSelection(peer, p)
		if (before+1 == d.seq) != want || b.viewportTop() != top {
			t.Fatalf("changes=%v, expected event=%v, seq %d -> %d, top %d -> %d",
				changes, want, before, d.seq, top, b.viewportTop())
		}
	}
	expect(nil, true)
	expect(M{"from": point(1, -3), "to": point(1, -3), "sha256": digest("b")}, true)
	expect(M{"rectangle": false, "sha256": digest("bcde\nfghij\nklmno\npqrs")}, true)
	for _, invalid := range []M{
		{"sha256": digest("unrelated")}, {"sha256": ""}, {"alternate": true}, {"columns": 13.0},
		{"rows": 2.0}, {"session_id": "moved"}, {"block_id": "wrong"}, {"from": point(1, -4)},
		{"from": point(1.25, -3)}, {"from": point(-1, -3)}, {"to": point(12, 0)}, {"to": point(2, 3)},
		{"to": point(0, 0)}, {"to": nil}, {"kind": "unknown"}, {"rectangle": "yes"},
	} {
		expect(invalid, false)
	}
	peer.gui = false
	expect(nil, false)
	peer.gui = true
	b.held = true
	expect(nil, false)
	b.held = false
	delete(peer.watch, b.ID)
	expect(nil, false)
	peer.watch[b.ID] = &Block{ID: b.ID}
	expect(nil, false)
	peer.watch[b.ID] = b
	write("prompt\r\n")
	top = b.viewportTop()
	expect(nil, false)
	if orderedRPC("saurus.selection", base) != orderedRPC("saurus.watch", M{}) {
		t.Fatal("a tab switch could overtake a completed selection")
	}
}
