//go:build ghostty && cgo

package main

import (
	"bytes"
	"fmt"
	"testing"
)

func checkReplayPrompts(t *testing.T, src, dst *ghostScreen) {
	t.Helper()
	if want, got := src.promptRows(), dst.promptRows(); len(want) == 0 || !bytes.Equal(want, got) {
		t.Errorf("expected prompt rows %v, got %v", want, got)
	}
	if src.cursorAtPrompt() != dst.cursorAtPrompt() {
		t.Errorf("expected at prompt %t after replay", src.cursorAtPrompt())
	}
	if want, got := src.render(1), dst.render(1); !bytes.Equal(want, got) {
		t.Errorf("text, style or cursor changed during replay: %q vs %q", want, got)
	}
}

func TestReplayShellMarks(t *testing.T) {
	for _, cols := range []int{10, 6, 20} {
		t.Run(fmt.Sprint(cols), func(t *testing.T) {
			g := newScreen(10, 4)
			defer g.free()
			g.write([]byte("old\r\nold\r\n\x1b]133;A\a\x1b[32m$ \x1b[0m\x1b]133;B\aprint 00011\x1b]133;C\a\r\nHello\r\n\x1b]133;D;0\a\x1b]133;A\a$ \x1b]133;B\a"))
			result := replaySnapshot(g.render(3), terminalSizeRequest{cols: cols, rows: 4})
			g.resize(cols, 4)
			dest := newScreen(cols, 4)
			defer dest.free()
			dest.write(result)
			checkReplayPrompts(t, g, dest)
			next := []byte("ls\x1b]133;C\a\r\nmore\r\n")
			g.write(next)
			dest.write(next)
			checkReplayPrompts(t, g, dest)
		})
	}
}

func TestReplayShellMarksUnderApplication(t *testing.T) {
	src := newScreen(32, 5)
	defer src.free()
	src.write([]byte("\x1b]133;A\a$ \x1b]133;B\avim\x1b]133;C\a\r\n\x1b[?1049happ\x1b[3"))
	dst := newScreen(32, 5)
	defer dst.free()
	dst.write(replaySnapshot(src.render(3), terminalSizeRequest{cols: 32, rows: 5}))
	for _, g := range []*ghostScreen{src, dst} {
		g.write([]byte("2meditor"))
		if !bytes.Contains(g.render(0), []byte("appeditor")) || len(g.promptRows()) != 0 {
			t.Fatal("replay leaked shell prompts into alternate screen or lost partial SGR")
		}
		g.write([]byte("\x1b[?1049l"))
	}
	checkReplayPrompts(t, src, dst)
}

func TestReplayShellMarksSplitSequence(t *testing.T) {
	src := newScreen(40, 6)
	defer src.free()
	src.write([]byte("plain\r\n" + "$ this only looks like a prompt\r\n"))
	if !bytes.Equal(src.render(1), src.replay()) {
		t.Fatal("replay changed unmarked output")
	}
	src.write([]byte("\x1b]133;A\a$ \x1b]133;B\aecho hello\x1b]133;C\a\r\nhello\r\n\x1b]13"))
	dst := newScreen(40, 6)
	defer dst.free()
	dst.write(src.replay())
	for _, g := range []*ghostScreen{src, dst} {
		g.write([]byte("3;A\a次 > \x1b]133;B\a"))
	}
	checkReplayPrompts(t, src, dst)
}
