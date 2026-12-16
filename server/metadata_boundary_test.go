//go:build ghostty && cgo

package main

import (
	"bytes"
	"testing"
)

func TestDeferredTerminalMetadata(t *testing.T) {
	// A spectator joining halfway through a control sequence gets current
	// metadata with its snapshot. Only existing readers get the queued edits.
	for _, tc := range []struct{ name, start, middle, end string }{
		{"utf8", "\xe7", "\x95", "\x8c"},
		{"rgb", "\x1b[48;", "2;1;2;3", "m"},
		{"title", "\x1b]2;", "progress", "\x07"},
		{"apc", "\x1b_foo", "test\x1b", "\\"},
		{"cancel", "\x1b[", "42", "\x18"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b := &Block{ghost: newScreen(90, 25), channels: map[*dataChannel]bool{}}
			defer b.ghost.free()
			channel := func(id uint64) *dataChannel {
				ch := &dataChannel{nonce: id, out: make(chan []byte, 32)}
				b.channels[ch] = true
				return ch
			}
			first := channel(21)
			b.writeVT([]byte(tc.start))
			oldest, theme, newSize := []byte("obsolete"), []byte("theme"), []byte("latest")
			b.publishMetadata(oldest, true)
			b.publishMetadata(theme, false)
			b.writeVT([]byte(tc.middle))
			b.publishMetadata(newSize, true)
			if !b.metadataPending || len(first.pending) != 2 {
				t.Fatal("lost boundary or resize coalescing")
			}
			second := channel(22)
			b.writeVT([]byte(tc.end + "next"))
			read := func(ch *dataChannel) []byte {
				var data []byte
				for len(ch.out) > 0 {
					data = append(data, (<-ch.out)...)
				}
				return data
			}
			want := []byte(tc.start + tc.middle + tc.end)
			want = append(want, first.metadata(theme)...)
			want = append(want, first.metadata(newSize)...)
			want = append(want, "next"...)
			if got := read(first); !bytes.Equal(got, want) {
				t.Fatalf("first %q, want %q", got, want)
			}
			if got := read(second); string(got) != tc.end+"next" {
				t.Fatalf("new reader received old metadata %q", got)
			}
			if b.metadataPending || len(first.pending) > 0 || first.resizeSlot != 0 {
				t.Fatal("kept flushed metadata")
			}
			ref := newScreen(90, 25)
			defer ref.free()
			ref.write([]byte(tc.start + tc.middle + tc.end + "next"))
			if !bytes.Equal(ref.render(1), b.ghost.render(1)) {
				t.Fatal("split changed the server's screen")
			}
		})
	}
}
