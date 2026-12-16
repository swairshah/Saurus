package main

import (
	"reflect"
	"strings"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func terminalTestWriter(b *Block) func(string) {
	b.trackModes()
	return func(s string) {
		b.ghost.write([]byte(s))
		b.writeEmulator([]byte(s))
	}
}

func TestTerminalModes(t *testing.T) {
	b := &Block{Cols: 80, Rows: 25, ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := terminalTestWriter(b)
	initial := b.modes()
	rows := initial["modes"].([]M)
	if len(rows) != 44 || initial["screen"] != "primary" {
		t.Fatalf("got %d modes on %v", len(rows), initial["screen"])
	}
	for _, row := range rows {
		if row["set"] != (row["default"] == true) || row["ansi"] == false || row["default"] == false {
			t.Fatalf("bad initial mode descriptor: %v", row)
		}
	}
	check := func(name string, enabled bool) {
		t.Helper()
		for _, row := range b.modes()["modes"].([]M) {
			if row["name"] == name {
				if row["set"] != enabled {
					t.Fatalf("wanted %s=%v, got %v", name, enabled, row)
				}
				return
			}
		}
		t.Fatalf("missing %s", name)
	}
	write("\x1b[4h\x1b[12l\x1b[?12;1003;1000;2004h\x1b[?2027l")
	check("insert", true)
	check("slow_scroll", false)
	check("send_receive_mode", false)
	check("cursor_blinking", true)
	check("mouse_event_normal", true)
	check("mouse_event_any", true)
	check("grapheme_cluster", false)
	write("\x1b[?25l\x1b[?25s\x1b[!")
	write("p")
	check("cursor_visible", true)
	check("insert", false)
	check("bracketed_paste", true)
	write("\x1b[?25")
	write("r")
	check("cursor_visible", false)
	write("primary\x1b[?1049h\x1b[?1049s\x1b[?1049l\x1b[?1049rrestored")
	if b.modes()["screen"] != "alternate" {
		t.Fatal("restore did not switch to the alternate screen")
	}
	capture := func(want string) {
		t.Helper()
		got, err := b.captureRequest(M{"trim": true})
		if err != nil || strings.TrimSpace(str(got, "content")) != want {
			t.Fatalf("wanted %q on restored screen, got %v (%v)", want, got, err)
		}
	}
	capture("restored")
	write("\x1b[?1049l")
	capture("primary")
	write("\x1bc\x1b[?25r")
	if got := b.modes(); !reflect.DeepEqual(initial, got) {
		t.Fatal("reset failed to restore default modes or discard saved state")
	}
}

func TestLocalCursorAppearanceReplay(t *testing.T) {
	b := &Block{Cols: 80, Rows: 25, ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25)}
	defer b.vt.Close()
	defer b.ghost.free()
	write := terminalTestWriter(b)
	const color = "\x1b]12;#ffa032\x1b\\"
	for _, s := range []string{"prompt> \x1b[6", " q\x1b[?12h\x1b]1", "2;#ffa0", "32\x1b", "\\"} {
		write(s)
	}
	if b.ghost.needsCursorReplay() {
		t.Fatal("a style change alone should not require a disposable snapshot")
	}
	replay := string(b.snapshot(terminalSizeRequest{}))
	if !strings.Contains(replay, "\x1b[5 q") || !strings.Contains(replay, color) {
		t.Fatalf("missing blinking bar or color: %q", replay)
	}
	write("\x1b[?12l\x1b]112\a")
	replay = string(b.snapshot(terminalSizeRequest{}))
	if !strings.Contains(replay, "\x1b[6 q") || strings.Contains(replay, "\x1b]12;") {
		t.Fatalf("expected steady bar in the viewer's theme: %q", replay)
	}
	write("\x1b[0 q")
	if replay = string(b.snapshot(terminalSizeRequest{})); strings.Contains(replay, " q") {
		t.Fatalf("unexpected explicit shape: %q", replay)
	}
}
