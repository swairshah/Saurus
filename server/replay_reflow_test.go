//go:build ghostty && cgo

package main

import (
	"bytes"
	"testing"
)

// Two identical grids can still differ in the location of hard line
// breaks. Compare both the selected text and the screen after reflow.
func compareReflow(t *testing.T, src, dst *ghostScreen, step string) {
	t.Helper()
	text := func(g *ghostScreen) string {
		s, ok := g.captureArea(captureOptions{trim: true, unwrap: true})
		if !ok {
			t.Fatal("could not read unwrapped text")
		}
		return s
	}
	if want, got := text(src), text(dst); want != got {
		t.Fatalf("%s: unwrapped text %q, got %q", step, want, got)
	}
	if !bytes.Equal(src.render(1), dst.render(1)) {
		t.Fatalf("%s: screen, cursor or modes changed, expected %q, got %q", step, src.render(1), dst.render(1))
	}
	if !bytes.Equal(src.promptRows(), dst.promptRows()) || src.cursorAtPrompt() != dst.cursorAtPrompt() {
		t.Fatalf("%s: prompt rows %v vs %v, at prompt %v vs %v", step, src.promptRows(), dst.promptRows(), src.cursorAtPrompt(), dst.cursorAtPrompt())
	}
}

func TestReplaySoftWrap(t *testing.T) {
	for _, tc := range []struct{ name, body string }{
		{"wrapped", "1234567890abcd\r\nend"},
		{"hard break", "1234567890\r\nabcd\r\nend"},
		{"wide and styled", "\x1b[42m123456789界abc\x1b[m\r\nend"},
		{"spaces", "12345678  abc\r\nend"},
		{"link", "\x1b]8;;https://example.org\x1b\\1234567890abcdef\x1b]8;;\x1b\\\r\nend"},
		{"prompt", "\x1b]133;A\a$ \x1b]133;B\a1234567890abcdef\x1b]133;C\a\r\noutput\r\n\x1b]133;A\a> \x1b]133;B\a"},
		{"long prompt", "\x1b]133;A\a1234567890$ \x1b]133;B\a1234567890abcdef\x1b]133;C\a\r\noutput\r\n\x1b]133;A\a> \x1b]133;B\a"},
		{"no wrap at attach", "1234567890abcdef\r\nend\x1b[?7l"},
		{"alternate", "1234567890abcdef\r\nend\x1b[?1049h12345678901\r\na"},
		{"history", "1234567890abc\r\n1234567890abc\r\n1234567890abcdef\r\n1234567890abcdef\r\nend"},
		{"pending", "1234567890"},
		{"margins", "1234567890abc\r\nend\x1b[?6h\x1b[2;4r\x1b[2;4H"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src, dst := newScreen(10, 5), newScreen(10, 5)
			defer src.free()
			defer dst.free()
			src.write([]byte(tc.body))
			dst.write(replaySnapshot(src.render(3), terminalSizeRequest{cols: 10, rows: 5}))
			compareReflow(t, src, dst, "attach")
			if alt, _ := src.mode(1049); alt {
				src.write([]byte("\x1b[?1049l"))
				dst.write([]byte("\x1b[?1049l"))
				compareReflow(t, src, dst, "return to shell")
			}
			for _, cols := range []int{15, 7, 20} {
				src.resize(cols, 5)
				dst.resize(cols, 5)
				compareReflow(t, src, dst, "resize")
			}
			src.write([]byte("typed"))
			dst.write([]byte("typed"))
			compareReflow(t, src, dst, "subsequent output")
		})
	}
}

func TestReplayViewerPrompt(t *testing.T) {
	const history = "previous command\r\noutput\r\n"
	const prompt = "\x1b[32muser@server:\x1b[m~/play$ \x1b]133;B\als"
	for _, tc := range []struct{ name, begin, end string }{
		{"ready", "", ""},
		{"unicode", "\xe7\x95", "\x8c"},
		{"color", "\x1b[48;2;22", ";43;33m"},
		{"title", "\x1b]2;new", " title\a"},
		{"cursor", "\x1b[2;", "4H"},
		{"mode", "\x1b[?20", "04h"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			owner := newScreen(16, 6)
			defer owner.free()
			owner.write([]byte(history + "\x1b]133;A;redraw=1\a" + prompt + tc.begin))
			frame := owner.render(3)
			for _, cols := range []int{10, 16, 34} {
				want := newScreen(16, 6)
				defer want.free()
				want.write([]byte(history + "\x1b]133;A;redraw=0\a" + prompt + tc.begin))
				want.resize(cols, 7)
				got := newScreen(cols, 7)
				defer got.free()
				replay := replaySnapshot(frame, terminalSizeRequest{cols: cols, rows: 7})
				if !bytes.HasSuffix(replay, []byte(tc.begin)) {
					t.Fatalf("lost partial input %q at %d columns", tc.begin, cols)
				}
				got.write(replay)
				compareReflow(t, want, got, "different viewer grid")
				for _, g := range []*ghostScreen{want, got} {
					g.write([]byte(tc.end + "X"))
					g.resize(25, 7)
					g.write([]byte("Y"))
				}
				compareReflow(t, want, got, "live input after resize")
			}
			if !bytes.Equal(frame, owner.render(3)) {
				t.Fatal("spectator changed the owner's terminal")
			}
		})
	}
}
