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

// Some full-screen programs use a separate DECSC/DECRC pair around
// mode 47 or 1047. Others let 1049 save the shell's cursor and rendition.
func TestReplayShellCursorBehindApp(t *testing.T) {
	for _, mode := range []int{47, 1047, 1049} {
		for _, cols := range []int{20, 28, 42} {
			for _, tc := range []struct{ name, shell, app, exit string }{
				{"simple", "shell>", "A", "!"},
				{"command", "\x1b]133;A;redraw=1\a$ \x1b]133;B\aeditor\x1b]133;C\a\r\n", "ABC", "!"},
				{"erase", "shell>\x1b[4;12H", "\x1b[2J\x1b[Happ", "!"},
				{"save", "shell>\x1b[2;4H\x1b7\x1b[4;3H", "\x1b[2J\x1b[Happ", "\x1b8!"},
				{"hidden", "\x1b[32mshell>\x1b[m\x1b[2;2H\x1b7", "\x1b[?25l\x1b[?7l\x1b[4;4H\x1b[42mapp\x1b[m", "\x1b[?7h\x1b[?25h\x1b8!"},
				{"color", "\x1b[31mshell>", "\x1b[2J\x1b[H\x1b[32mapp", "!"},
				{"partial", "shell>", "\x1b[2J\x1b[Happ\x1b[3", "!"},
				{"foreground reset", "\x1b[31mshell>", "\x1b[m\x1b[2J\x1b[Happ", "!"},
				{"background reset", "\x1b[43mshell>", "\x1b[m\x1b[2J\x1b[Happ", "!"},
				{"saved color", "\x1b[43mshell>\x1b7\x1b[0m", "\x1b[2J\x1b[Happ", "\x1b8!"},
				{"application save", "shell>", "\x1b[2J\x1b[Happ\x1b7\x1b[3;2H", "!"},
				{"pending", "\x1b]133;A;redraw=1\a$ \x1b]133;B\aeditor", "\x1b[2J\x1b[Happ", "!"},
			} {
				t.Run(fmt.Sprintf("%d/%d/%s", mode, cols, tc.name), func(t *testing.T) {
					src, dst := newScreen(28, 5), newScreen(cols, 5)
					defer src.free()
					defer dst.free()
					src.write([]byte(tc.shell + fmt.Sprintf("\x1b[?%dh", mode) + tc.app))
					dst.write(replaySnapshot(src.render(3), terminalSizeRequest{cols: cols, rows: 5}))
					if cols != 28 {
						src.resize(cols, 5)
					}
					for _, s := range []string{"", "1mhello", fmt.Sprintf("\x1b[?%dl%s", mode, tc.exit)} {
						src.write([]byte(s))
						dst.write([]byte(s))
						if !bytes.Equal(src.render(1), dst.render(1)) {
							t.Fatalf("after %q, expected %q, got %q", s, src.render(1), dst.render(1))
						}
					}
				})
			}
		}
	}
}

// The initial frame is identical even if replay loses DECSC. The first
// DECRC and subsequent printable byte reveal the saved location and color.
func TestReplaySavedCursor(t *testing.T) {
	for _, mode := range []int{0, 47, 1047, 1049} {
		entry := ""
		if mode != 0 {
			entry = fmt.Sprintf("\x1b[?%dh", mode)
		}
		for _, width := range []int{20, 32} {
			for _, tc := range []struct{ name, body, live string }{
				{"simple", "\x1b[2;9H\x1b7", "\x1b8!"},
				{"styled", "\x1b[32;44m\x1b[3;2H\x1b7\x1b[m", "\x1b8!"},
				{"truecolor", "\x1b[1;3;38;2;222;123;12m\x1b[3;12H\x1b7\x1b[m", "\x1b8!"},
				{"ansi", "\x1b[2;9H\x1b[s", "\x1b[u!"},
				{"private", "\x1b[2;9H\x1b[?1048h", "\x1b[?1048l!"},
				{"pending", "\x1b[2;20HZ\x1b7", "\x1b8!"},
				{"origin", "\x1b[2;5r\x1b[?6h\x1b[2;3H\x1b7\x1b[?6l", "\x1b8!"},
				{"origin2", "\x1b[2;5r\x1b[2;3H\x1b7\x1b[?6h", "\x1b8!"},
				{"protect", "\x1b[1\"q\x1b[2;5H\x1b7\x1b[0\"q", "\x1b8!"},
				{"marked", "\x1b]133;A;redraw=0\x07$ \x1b]133;B\x07\x1b7", "\x1b8!"},
			} {
				t.Run(fmt.Sprintf("%d/%d/%s", mode, width, tc.name), func(t *testing.T) {
					b := &Block{Cols: 20, Rows: 6, ghost: newScreen(20, 6), vt: vt.NewEmulator(20, 6)}
					defer b.ghost.free()
					defer b.vt.Close()
					write := terminalTestWriter(b)
					write("shell>" + entry + "\x1b[H" + tc.body + "\x1b[Htext")
					size := terminalSizeRequest{cols: width, rows: 6}
					frame := b.ghost.render(3)
					local := b.snapshot(size)
					remote := replaySnapshot(frame, size)
					if !bytes.Equal(frame, b.ghost.render(3)) {
						t.Fatal("attachment changed the live terminal")
					}
					if width != 20 {
						b.ghost.resize(width, 6)
					}
					viewers := []*ghostScreen{newScreen(width, 6), newScreen(width, 6)}
					for i, replay := range [][]byte{local, remote} {
						defer viewers[i].free()
						viewers[i].write(replay)
						compareReflow(t, b.ghost, viewers[i], "before DECRC")
					}
					b.ghost.write([]byte(tc.live))
					for _, viewer := range viewers {
						viewer.write([]byte(tc.live))
						compareReflow(t, b.ghost, viewer, "after DECRC")
					}
				})
			}
		}
	}
}
