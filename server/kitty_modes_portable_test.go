//go:build !ghostty || !cgo

package main

import "testing"

func TestPortableKeyboardReplay(t *testing.T) {
	source, write := keyboardTerminal(t)
	viewer, receive := keyboardTerminal(t)
	write("\x1b[>4;2m\x1b[=4u\x1b[>31u\x1b[?1049h\x1b[=7u\x1b[>u")
	for _, cmd := range []string{"", "\x1b[?1049l"} {
		write(cmd)
		receive(string(source.snapshot(terminalSizeRequest{})))
		if !viewer.ghost.modifyOtherKeys {
			t.Fatal("lost modifyOtherKeys during replay")
		}
		if viewer.ghost.alternate != source.ghost.alternate || viewer.ghost.mainKeys != source.ghost.mainKeys || viewer.ghost.altKeys != source.ghost.altKeys {
			t.Fatalf("keyboard state lost in snapshot after %q: %+v %+v", cmd, viewer.ghost.mainKeys, viewer.ghost.altKeys)
		}
	}
}
