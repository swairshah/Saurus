package main

import (
	"fmt"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func keyboardTerminal(t *testing.T) (*Block, func(string)) {
	t.Helper()
	b := &Block{Cols: 80, Rows: 25, ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25), input: make(chan []byte, 32)}
	t.Cleanup(func() { b.ghost.free(); b.vt.Close() })
	return b, terminalTestWriter(b)
}

func TestKeyboardNegotiation(t *testing.T) {
	b, write := keyboardTerminal(t)
	check := func(cmd string, want int) {
		t.Helper()
		// The PTY can split a sequence between arbitrary bytes.
		for _, c := range []byte(cmd + "\x1b[?u") {
			write(string(c))
		}
		select {
		case reply := <-b.input:
			if string(reply) != fmt.Sprintf("\x1b[?%du", want) {
				t.Fatalf("%q: response %q, wanted flags %d", cmd, reply, want)
			}
		default:
			t.Fatalf("%q: no reply", cmd)
		}
		got, err := b.captureRequest(M{"trim": true, "format": "vt", "extra_kitty_keyboard": true})
		expected := ""
		if want > 0 {
			expected = fmt.Sprintf("\x1b[=%d;1u", want)
		}
		if err != nil || str(got, "content") != expected {
			t.Fatalf("%q: capture %q, expected %q (%v)", cmd, str(got, "content"), expected, err)
		}
	}
	check("", 0)
	check("\x1b[=1u\x1b[>11u", 11)
	check("\x1b[=4;2u", 15)
	check("\x1b[=2;3u", 13)
	check("\x1b[<0u\x1b[=32u\x1b[=1;4u", 13)
	check("\x1b[>u", 0)
	check("\x1b[<u", 13)
	check("\x1b[?1049h", 0)
	check("\x1b[>31u", 31)
	check("\x1b[?1049l", 13)
	check("\x1b[<u", 1)
	check("\x1b[?1049h", 31)
	check("\x1b[<500u", 0)
	check("\x1b[?1049l\x1b[!p", 1)
	for i := 2; i <= 10; i++ {
		check(fmt.Sprintf("\x1b[>%du", i), i)
	}
	check("\x1b[<7u", 3)
	check("\x1b[<u", 0)
	check("\x1b[>9u\x1bc", 0)
	b.responders.Store(1)
	write("\x1b[?u")
	select {
	case data := <-b.input:
		t.Fatalf("duplicate reply while viewer active: %q", data)
	default:
	}
}
