package main

import (
	"strings"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestTerminalEdits(t *testing.T) {
	b := &Block{Cols: 20, Rows: 4, vt: vt.NewEmulator(20, 4), ghost: newScreen(20, 4)}
	defer b.vt.Close()
	defer b.ghost.free()
	write := func(data string) {
		b.vt.WriteString(data)
		b.ghost.write([]byte(data))
	}
	edit := func(action, want string) {
		t.Helper()
		if _, err := (&Server{}).terminalMethod(nil, b, action, nil); err != nil {
			t.Fatal(err)
		}
		got := strings.TrimSpace(b.format(false, false))
		if got != want {
			t.Fatalf("%s gave %q, want %q", action, got, want)
		}
	}
	write(strings.Repeat("old\r\n", 10) + "\x1b[32mprompt abc\x1b[2D")
	edit("clear", "prompt abc")
	write("X")
	edit("clear", "prompt aXc")
	write("\x1b[?1049hfull\r\nscreen")
	edit("clear", "full\nscreen")
	edit("reset", "")
	if b.alternateScreen() {
		t.Fatal("reset left the alternate screen active")
	}
	write("next")
	edit("clear", "next")
}
