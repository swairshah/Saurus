//go:build ghostty && cgo

package main

import (
	"strings"
	"testing"
)

func TestNativeCaptureWhitespace(t *testing.T) {
	b := Block{Cols: 12, Rows: 8, ghost: newScreen(12, 8)}
	defer b.ghost.free()
	b.ghost.write([]byte("word  \r\n\r\nnext  \r\n  \r\n "))
	for _, tc := range []struct {
		opts M
		want string
	}{
		{M{}, "word  \n\nnext  \n  \n "},
		{M{"trim": false}, "word  \n\nnext  \n  \n "},
		{M{"trim": true}, "word\n\nnext\n\n"},
		{M{"format": "vt", "trim": true}, "word  \r\n\r\nnext  \r\n  \r\n "},
	} {
		got, err := b.captureRequest(tc.opts)
		if text := str(got, "content"); err != nil || text != tc.want {
			t.Errorf("%v got %q, %v, want %q", tc.opts, text, err, tc.want)
		}
	}
}

func TestNativeSelection(t *testing.T) {
	block := Block{Cols: 10, Rows: 4, ghost: newScreen(10, 4)}
	defer block.ghost.free()
	block.ghost.write([]byte("abcd\r\nefgh\r\n0123456789XYZ"))
	point := func(x, y int) M { return M{"tag": "active", "x": float64(x), "y": float64(y)} }
	cases := []struct {
		a        M
		expected string
	}{
		{M{"area": M{"from": point(1, 0), "to": point(2, 1), "rectangle": true}}, "bc\nfg"},
		{M{"area": M{"from": point(1, 0), "to": point(2, 1)}}, "bcd\nefg"},
		{M{"area": M{"from": point(0, 2), "to": "cursor"}, "unwrap": true}, "0123456789XYZ"},
		{M{"area": M{"from": point(0, 2), "to": "cursor"}}, "0123456789\nXYZ"},
	}
	for _, tc := range cases {
		got, e := block.captureRequest(tc.a)
		if e != nil || str(got, "content") != tc.expected {
			t.Fatalf("%v got %q err %v want %q", tc.a, str(got, "content"), e, tc.expected)
		}
	}
	for _, a := range []M{{"format": "plain"}, {"area": M{"from": point(-1, 1)}}, {"area": M{"from": point(0, 4)}}, {"area": M{"from": M{"tag": "history"}}}} {
		if _, e := block.captureRequest(a); e == nil {
			t.Fatalf("accepted %v", a)
		}
	}
	block.ghost.write([]byte("\r\nmore\r\nlines"))
	v, e := block.captureRequest(M{"area": M{"from": M{"tag": "history"}, "to": M{"tag": "history", "x": float64(3)}}})
	if e != nil || str(v, "content") != "abcd" {
		t.Fatal(v, e)
	}
	block.ghost.write([]byte("\x1b[?1049h\x1b[H\x1b[2J\x1b[32mALT\x1b[0m"))
	r, e := block.captureRequest(M{"area": M{"from": point(0, 0)}, "format": "vt", "trim": true})
	if e != nil || !strings.Contains(str(r, "content"), "ALT") || strings.Contains(str(r, "content"), "more") {
		t.Fatal(r, e)
	}
}

func TestMouseSelectionUsesActiveGhosttyGrid(t *testing.T) {
	b := Block{Cols: 10, Rows: 3, ghost: newScreen(10, 3)}
	defer b.ghost.free()
	b.ghost.write([]byte("history\r\n0123456789XYZ\r\n\x1b]8;;https://example.org/\x1b\\link\x1b]8;;\x1b\\"))
	var p mouseSelection
	var got []string
	emit := func(name string, m M) {
		got = append(got, name+":"+str(m, "text")+str(m, "url"))
	}
	p.handle(&b, captureCell{7, 0}, false, emit)
	p.handle(&b, captureCell{2, 1}, true, emit)
	p.handle(&b, captureCell{0, 2}, false, emit)
	p.handle(&b, captureCell{0, 2}, true, emit)
	if strings.Join(got, " ") != "selection_copied:789XYZ url_clicked:https://example.org/" {
		t.Fatal(got)
	}
}
