//go:build ghostty && cgo

package main

import (
	"fmt"
	"strings"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestTerminalColorReplies(t *testing.T) {
	b := &Block{ghost: newScreen(80, 24), vt: vt.NewEmulator(80, 24), input: make(chan []byte, 10)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := terminalTestWriter(b)
	check := func(query, want string) {
		t.Helper()
		write(query)
		var got []byte
		for len(b.input) > 0 {
			got = append(got, (<-b.input)...)
		}
		if string(got) != want {
			t.Fatalf("query %q returned %q, want %q", query, got, want)
		}
	}
	const query = "\x1b]4;20;?\a"
	const normal = "\x1b]4;20;rgb:4545/6767/8989\a"
	const override = "\x1b]4;20;rgb:1212/3434/5656\a"
	theme, err := parseTheme(M{"foreground": "ccccdd", "background": "222233", "cursor": "123456", "palette": []any{"20=456789"}})
	if err != nil {
		t.Fatal(err)
	}
	b.applyTheme(theme)
	// Split queries, 8-bit indices, multiple pairs, and both terminators.
	check("\x1b]4;2", "")
	check("0;?;255;?\a", normal+"\x1b]4;255;rgb:eeee/eeee/eeee\a")
	check("\x1b]4;20;?\x1b\\", strings.TrimSuffix(normal, "\a")+"\x1b\\")
	check("\x1b]4;20;#123456;20;?\a", override)
	check(query, override)
	check("\x1b]104;20\a"+query, normal)
	check("\x1b]4;20;?;256;?;20;?\a", normal+normal)
	check("\x1b]4;20;?;270;?;20;?\a", normal)
	check("\x1b]10;?\a\x1b]11;?\a\x1b]12;?\a",
		"\x1b]10;rgb:cccc/cccc/dddd\a\x1b]11;rgb:2222/2222/3333\a\x1b]12;rgb:1212/3434/5656\a")
	b.responders.Store(1)
	check(query+"\x1b]11;?\a", "")
	b.responders.Store(0)
	check(query, normal)
	var batch strings.Builder
	for i := range 256 {
		fmt.Fprintf(&batch, "\x1b]4;%d;?\x1b\\", i)
	}
	write(batch.String())
	if len(b.input) != 1 || strings.Count(string(<-b.input), "rgb:") != 256 {
		t.Fatal("incomplete palette")
	}
}
