package main

import (
	"strings"
	"testing"
	"time"

	"github.com/charmbracelet/x/vt"
)

func TestSelectionEventBudget(t *testing.T) {
	b := new(Block)
	for _, s := range []string{strings.Repeat("x", 49127), strings.Repeat("&", 8188)} {
		event := b.selectionPayload(s)
		if event["text"] != s || event["bytes"] != len(s) || event["id"] != nil {
			t.Fatalf("selection of %d bytes did not fit", len(s))
		}
	}
	for _, s := range []string{strings.Repeat("x", 49128), strings.Repeat("&", 8189), strings.Repeat("π", 26000)} {
		event := b.selectionPayload(s)
		if event["id"] == nil || event["bytes"] != len(s) || event["text"] != nil {
			t.Fatalf("selection of %d bytes should be paged", len(s))
		}
		id := float64(event["id"].(int))
		chunk, err := b.readBlob(M{"id": id, "max_bytes": float64(32768)})
		if err != nil || chunk["total"] != len(s) || !strings.HasPrefix(s, str(chunk, "data")) || chunk["eof"] != false {
			t.Fatalf("read selection blob %v: %v", id, err)
		}
		if _, err := b.clipboardRead(M{}); err == nil {
			t.Fatal("selecting text wrote to the OSC 52 clipboard")
		}
	}
}

func TestMouseSelectionScope(t *testing.T) {
	b := &Block{Cols: 24, Rows: 5, ghost: newScreen(24, 5), vt: vt.NewEmulator(24, 5), input: make(chan []byte, 8)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := func(s string) {
		b.ghost.write([]byte(s))
		_, _ = b.vt.Write([]byte(s))
	}
	write("first group\r\nsecond group")
	var events []string
	post := func(name string, m M) { events = append(events, name+":"+str(m, "text")) }
	mouse := func(p *mouseSelection, action string, x, y int, mods string) {
		t.Helper()
		if err := b.pointerEvent("mouse", M{"x": float64(x), "y": float64(y), "action": action, "button": "left", "mods": mods}, p, post); err != nil {
			t.Fatal(err)
		}
	}
	var a, other mouseSelection
	mouse(&a, "press", 0, 0, "")
	mouse(&other, "release", 4, 0, "")
	mouse(&other, "press", 0, 1, "")
	mouse(&a, "release", 4, 0, "")
	mouse(&other, "release", 5, 1, "")
	mouse(&other, "release", 8, 0, "")
	if strings.Join(events, ",") != "selection_copied:first,selection_copied:second" || len(b.input) > 0 {
		t.Fatal(events)
	}
	events = nil
	a.when = time.Now().Add(-time.Second)
	mouse(&a, "press", 0, 0, "")
	mouse(&a, "release", 0, 0, "")
	mouse(&a, "press", 1, 0, "")
	b.processGeneration++
	mouse(&a, "release", 3, 0, "")
	mouse(&a, "press", 1, 0, "")
	b.Exited = true // resize the fixture grid without a real PTY
	if err := b.resize(23, 5); err != nil {
		t.Fatal(err)
	}
	b.Exited = false
	mouse(&a, "release", 3, 0, "")
	if len(events) != 0 {
		t.Fatal(events)
	}

	write("\x1b[?1000h\x1b[?1006h")
	b.ghost.fallbackMode(1000, true)
	b.ghost.fallbackMode(1006, true)
	mouse(&a, "press", 1, 0, "shift")
	mouse(&a, "release", 4, 0, "shift")
	if len(b.input) != 0 || len(events) != 1 || events[0] != "selection_copied:irst" {
		t.Fatal(events)
	}
	b.processGeneration++
	mouse(&a, "press", 0, 0, "")
	mouse(&a, "release", 3, 0, "")
	if len(b.input) != 2 || string(<-b.input) != "\x1b[<0;1;1M" || string(<-b.input) != "\x1b[<0;4;1m" || len(events) != 1 {
		t.Fatal("selection intercepted mouse input from the next program")
	}
}

func TestWheelMovesViewportOrReportsToPTY(t *testing.T) {
	b := &Block{Cols: 20, Rows: 3, ghost: newScreen(20, 3), vt: vt.NewEmulator(20, 3),
		input: make(chan []byte, 16), cellWidth: 8, cellHeight: 20}
	defer b.ghost.free()
	defer b.vt.Close()
	write := func(data string) {
		b.ghost.write([]byte(data))
		_, _ = b.vt.Write([]byte(data))
	}
	write("first\r\nsecond\r\nthird\r\nfourth\r\nfifth")
	var pointer mouseSelection
	wheel := func(dx, dy float64) {
		t.Helper()
		p := M{"delta_x": dx, "delta_y": dy, "mods": "ctrl+shift"}
		if err := b.pointerEvent("wheel", p, &pointer, nil); err != nil {
			t.Fatal(err)
		}
	}
	check := func(want int) {
		t.Helper()
		if got := b.viewportTop(); got != want || len(b.input) != 0 {
			t.Fatalf("top=%d, want %d, queued %d writes", got, want, len(b.input))
		}
	}
	check(2)
	wheel(50, -9.99)
	check(2)
	wheel(50, -10)
	check(1)
	write("\r\nsixth")
	check(1)
	wheel(0, -1e20)
	check(0)
	wheel(0, 1e20)
	check(3)
	write("\x1b[?1000h\x1b[?1006h")
	b.ghost.fallbackMode(1000, true)
	b.ghost.fallbackMode(1006, true)
	wheel(0, 0)
	check(3)
	for _, sample := range []struct {
		x, y float64
		want string
	}{
		{0, -.1, "\x1b[<84;1;1M"},
		{-1, 1, "\x1b[<85;1;1M"},
		{-4, -3, "\x1b[<86;1;1M"},
		{2, 1, "\x1b[<87;1;1M"},
	} {
		wheel(sample.x, sample.y)
		if len(b.input) != 1 || string(<-b.input) != sample.want {
			t.Fatalf("wrong wheel report for (%g,%g)", sample.x, sample.y)
		}
	}
	check(3)
}

func TestMouseMotionAndOutOfBoundsRelease(t *testing.T) {
	b := &Block{Cols: 80, Rows: 25, cellWidth: 9, cellHeight: 17,
		ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25), input: make(chan []byte, 16)}
	defer b.ghost.free()
	defer b.vt.Close()
	var pointer mouseSelection
	send := func(action string, x, y int, want string) {
		t.Helper()
		payload := M{"x": float64(x), "y": float64(y), "button": "right", "action": action}
		if err := b.pointerEvent("mouse", payload, &pointer, nil); err != nil {
			t.Fatal(err)
		}
		var got string
		select {
		case data := <-b.input:
			got = string(data)
		default:
		}
		if got != want {
			t.Fatalf("%s at (%d, %d) sent %q, want %q", action, x, y, got, want)
		}
	}
	b.ghost.write([]byte("\x1b[?1003h\x1b[?1006h"))
	b.ghost.fallbackMode(1003, true)
	b.ghost.fallbackMode(1006, true)
	send("motion", 3, 1, "\x1b[<34;4;2M")
	send("motion", 3, 1, "")
	b.cellWidth = 11
	send("motion", 3, 1, "\x1b[<34;4;2M")
	send("motion", -1, 29, "")
	send("release", -1, 29, "\x1b[<2;1;25m")
	b.ghost.write([]byte("\x1b[?1016h"))
	b.ghost.fallbackMode(1016, true)
	send("release", -1, 29, "\x1b[<2;-6;502m")
	b.ghost.write([]byte("\x1b[?1000h"))
	b.ghost.fallbackMode(1000, true)
	send("motion", 4, 1, "")
}
