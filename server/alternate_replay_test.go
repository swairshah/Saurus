//go:build ghostty && cgo

package main

import (
	"bytes"
	"fmt"
	"testing"

	"github.com/charmbracelet/x/vt"
)

// A subscription can start in the middle of any PTY write, including when
// both clients already share the same size and the shell is on screen.
func TestLiveReplayBoundary(t *testing.T) {
	for _, tc := range []struct{ name, start, end string }{
		{"color", "\x1b[48;2;22", ";43;33mhi"},
		{"position", "\x1b[2;", "4Hhi"},
		{"utf8", "\xe7\x95", "\x8chi"},
		{"fullscreen", "\x1b[?10", "49h\x1b[Hhi"},
		{"title", "\x1b]2;new", " title\x07hi"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b := &Block{Cols: 32, Rows: 4, vt: vt.NewEmulator(32, 4), ghost: newScreen(32, 4)}
			defer b.vt.Close()
			defer b.ghost.free()
			first := "shell>" + tc.start
			b.vt.WriteString(first)
			b.ghost.write([]byte(first))
			joined := newScreen(32, 4)
			defer joined.free()
			joined.write(b.snapshot(terminalSizeRequest{cols: 32, rows: 4}))
			joined.write([]byte(tc.end))
			b.ghost.write([]byte(tc.end))
			if want, got := b.ghost.render(1), joined.render(1); !bytes.Equal(want, got) {
				t.Errorf("replay differs after %s: expected %q, got %q", tc.name, b.ghost.render(0), joined.render(0))
			}
		})
	}
}

func TestAlternateReplay(t *testing.T) {
	source := newScreen(143, 36)
	defer source.free()
	source.write([]byte("\x1bcprimary>\x1b[?1049h\x1b[?1003h\x1b[?1006h\x1b[?2004h"))
	for row := 1; row <= 36; row++ {
		source.write([]byte(fmt.Sprintf("\x1b[%d;1H\x1b[48;2;18;18;18m%03d%140s\x1b[0m", row, row, "edge")))
	}
	source.write([]byte("\x1b[5;34r\x1b[34;8H\x1b[4"))
	replay := replaySnapshot(source.render(3), terminalSizeRequest{cols: 143, rows: 36})
	dest := newScreen(143, 36)
	defer dest.free()
	dest.write(replay)
	for _, mode := range []int{1049, 1003, 1006, 2004} {
		if v, _ := dest.mode(mode); !v {
			t.Errorf("missing mode %d", mode)
		}
	}
	// The snapshot ends inside a color escape. Scroll just the table, erase
	// the first highlighted row and return to the pre-application shell.
	for _, s := range []string{"1mnew\x1b[0m", "\x1b[34;1H\n\x1b[2Kbottom\x1b[1;1H\x1b[Kfirst", "\x1b[?1049l!"} {
		source.write([]byte(s))
		dest.write([]byte(s))
		a, b := source.render(1), dest.render(1)
		if !bytes.Equal(a, b) {
			i := 0
			for i < min(len(a), len(b)) && a[i] == b[i] {
				i++
			}
			t.Errorf("after %q VT offset %d, want %q got %q", s, i, a[i:min(len(a), i+48)], b[i:min(len(b), i+48)])
		}
	}
}
