//go:build ghostty && cgo

package main

import (
	"bytes"
	"testing"
)

func TestReplayPromptPosition(t *testing.T) {
	for _, grid := range [][2]int{{80, 24}, {110, 38}, {70, 17}, {130, 24}} {
		for _, lines := range []int{0, 7, 22, 23, 30, 42, 150} {
			source := newScreen(80, 24)
			source.write(bytes.Repeat(append(bytes.Repeat([]byte("x"), 100), '\r', '\n'), lines))
			source.write([]byte("\x1b[32muser@server\x1b[0m:~/play$ "))
			replay := replaySnapshot(source.render(3), terminalSizeRequest{cols: grid[0], rows: grid[1]})
			source.resize(grid[0], grid[1])
			_, x, y, _ := source.capturePosition()
			source.free()
			dest := newScreen(grid[0], grid[1])
			dest.write(replay)
			_, col, row, _ := dest.capturePosition()
			dest.write([]byte("ls\r\n"))
			screen := dest.render(0)
			if x != col || y != row || !bytes.Contains(screen, []byte("user@server:~/play$ ls")) {
				t.Errorf("grid %v lines %d, expected cursor %d,%d got %d,%d after replay, tail %q", grid, lines, x, y, col, row, replay[max(0, len(replay)-135):])
			}
			dest.free()
		}
	}
}
