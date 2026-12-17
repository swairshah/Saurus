//go:build ghostty && cgo

package main

import (
	"fmt"
	"io"
	"strings"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func replyFixture(t *testing.T) (*Block, func(string), func(string, string)) {
	t.Helper()
	b := &Block{Cols: 80, Rows: 24, cellWidth: 8, cellHeight: 16, Exited: true, ghost: newScreen(80, 24), vt: vt.NewEmulator(80, 24), input: make(chan []byte, 8)}
	t.Cleanup(b.ghost.free)
	t.Cleanup(func() { b.vt.Close() })
	go io.Copy(io.Discard, b.vt)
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
	return b, write, check
}

func TestTerminalColorReplies(t *testing.T) {
	b, write, check := replyFixture(t)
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

func TestTerminalDeviceReplies(t *testing.T) {
	b, _, check := replyFixture(t)
	check("\x1b[5n\x1b[6n\x1b[?6n\x1b[?25$p", "\x1b[0n\x1b[1;1R\x1b[?1;1;1R\x1b[?25;1$y")
	check("\x1b[c\x1b[>c\x1b[=c", "\x1b[?62;22c\x1b[>1;0;0c\x1bP!|00000000\x1b\\")
	check("\x1b[14t\x1b[16t\x1b[18t\x1b[19t", "\x1b[4;384;640t\x1b[6;16;8t\x1b[8;24;80t\x1b[9;24;80t")
	check("\x1b[?996n", "\x1b[?997;1n")
	theme, err := parseTheme(M{"scheme": "light"})
	if err != nil {
		t.Fatal(err)
	}
	b.applyTheme(theme)
	check("\x1b[?996n", "\x1b[?997;2n")
	if err := b.resize(80, 24, 11, 23); err != nil {
		t.Fatal(err)
	}
	check("\x1b[16t\x1b[?2048h", "\x1b[6;23;11t\x1b[48;24;80;552;880t")
	if err := b.resize(85, 30, 10, 20); err != nil {
		t.Fatal(err)
	}
	check("", "\x1b[48;30;85;600;850t")
	b.responders.Store(1)
	check("\x1b[5n\x1b[6n\x1b[18t\x1b[?996n", "")
}

func TestAgentStartupProbesKeepWireOrder(t *testing.T) {
	b, _, _ := replyFixture(t)
	b.registerProgramStatus(nil)
	for _, end := range []string{"\x1b\\", "\a"} {
		query := []byte("\x1b[?u\x1b]7501;?" + end + "\x1b[c")
		for split := 0; split <= len(query); split++ {
			b.consumePTY(query[:split])
			b.consumePTY(query[split:])
			var got []byte
			for len(b.input) > 0 {
				got = append(got, (<-b.input)...)
			}
			if string(got) != "\x1b[?0u"+programStatusReply+"\x1b[?62;22c" {
				t.Fatalf("%q split at %d: %q", query, split, got)
			}
		}
	}
	b.consumePTY([]byte("\x1b]7501;?\x18\x1b]2;literal 7501;?\a"))
	if len(b.input) != 0 {
		t.Fatal("answered canceled or unrelated OSC")
	}
}
