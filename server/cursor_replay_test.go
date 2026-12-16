//go:build ghostty && cgo

package main

import (
	"bytes"
	"fmt"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestCursorAppearanceReplay(t *testing.T) {
	const tint = "\x1b]12;#36cc72\x1b\\"
	for _, alt := range []bool{false, true} {
		for shape := 0; shape <= 6; shape++ {
			t.Run(fmt.Sprintf("alt=%t/shape=%d", alt, shape), func(t *testing.T) {
				b := &Block{Cols: 80, Rows: 25, ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25)}
				defer b.ghost.free()
				defer b.vt.Close()
				write := terminalTestWriter(b)
				theme, _ := parseTheme(M{"cursor": "#673215"})
				b.ghost.theme(theme)
				write("primary")
				if alt {
					write("\x1b[?1049h")
				}
				style := fmt.Sprintf("\x1b[%d q", shape)
				write("hello" + style + "\x1b]12;rgb:36/cc/72\a\x1b]2;part")
				before := b.ghost.render(3)
				for _, grid := range []terminalSizeRequest{{}, {cols: 112, rows: 32}} {
					frame := b.snapshot(grid)
					if !bytes.HasSuffix(frame, []byte(tint+"\x1b]2;part")) {
						t.Fatalf("missing color before continuation: %q", frame)
					}
					if shape > 0 && bytes.Count(frame, []byte(style)) != 1 {
						t.Fatalf("missing cursor %d: %q", shape, frame)
					}
					if shape == 0 && bytes.Contains(frame, []byte(" q")) {
						t.Fatalf("overrode the viewer's default cursor: %q", frame)
					}
					if alt && shape > 0 && bytes.Index(frame, []byte(style)) < bytes.Index(frame, []byte("\x1b[?1049h")) {
						t.Fatalf("styled wrong screen: %q", frame)
					}
				}
				if !bytes.Equal(before, b.ghost.render(3)) {
					t.Fatal("replay mutated the active PTY")
				}
				write("ial\a\x1b[0 q\x1b]112\a")
				reset := b.snapshot(terminalSizeRequest{cols: 83, rows: 27})
				if bytes.Contains(reset, []byte(" q")) || bytes.Contains(reset, []byte("\x1b]12;")) {
					t.Fatalf("pinned the viewer's default appearance: %q", reset)
				}
			})
		}
	}
}

func TestCursorOverrideMatchingTheme(t *testing.T) {
	b := &Block{Cols: 80, Rows: 25, ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := terminalTestWriter(b)
	theme, _ := parseTheme(M{"cursor": "#36cc72"})
	b.ghost.theme(theme)
	for _, step := range []struct {
		output string
		pinned bool
	}{
		{"prompt> ", false},
		{"\x1b]12;#36cc72\a", true},
		{"\x1b]112\a", false},
		{"\x1b]10;#abcdef;#000000;rgb:36/cc/72\a", true},
	} {
		write(step.output)
		before := b.ghost.render(3)
		for _, grid := range []terminalSizeRequest{{}, {cols: 84, rows: 26}} {
			frame := b.snapshot(grid)
			if got := bytes.Contains(frame, []byte("\x1b]12;#36cc72\x1b\\")); got != step.pinned {
				t.Errorf("after %q at %v, expected pinned=%t, got %q", step.output, grid, step.pinned, frame)
			}
			if !bytes.Equal(before, b.ghost.render(3)) {
				t.Fatal("reading the cursor changed the live terminal")
			}
		}
	}
}

func TestReplayCursorBlinkModeOverridesShape(t *testing.T) {
	for _, tc := range []struct{ seq, want string }{
		{"\x1b[6 q\x1b[?12h", "\x1b[5 q"},
		{"\x1b[1 q\x1b[?12l", "\x1b[2 q"},
		{"\x1b[3 q\x1b[?25l", "\x1b[3 q"},
		{"\x1b[?12h", "\x1b[?12h"},
	} {
		src := newScreen(24, 6)
		src.write([]byte(tc.seq))
		replay := replaySnapshot(src.render(3), terminalSizeRequest{})
		src.free()
		if !bytes.Contains(replay, []byte(tc.want)) {
			t.Errorf("expected %q in %q", tc.want, replay)
		}
	}
}
