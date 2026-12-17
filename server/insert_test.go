package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestInsertBatch(t *testing.T) {
	p := &Peer{}
	b := &Block{input: make(chan []byte, 2), ghost: newScreen(80, 25)}
	defer b.ghost.free()
	makeTransfer := func(path string) *transfer { return &transfer{upload: true, path: path} }
	first, second := makeTransfer("a"), makeTransfer("b' s")
	arg := func(i int) M { return M{"batch": "test", "count": float64(2), "index": float64(i)} }
	if p.reserveUpload(b, first, arg(0)) != nil || p.reserveUpload(b, second, arg(1)) != nil {
		t.Fatal("reserve failed")
	}
	if p.reserveUpload(b, first, arg(0)) == nil || p.reserveUpload(b, first, arg(2)) == nil {
		t.Fatal("bad index accepted")
	}
	if e := p.completeUpload(b, second); e != nil || len(b.input) != 0 {
		t.Fatal("partial batch", e)
	}
	if e := p.completeUpload(b, first); e != nil || len(b.input) != 1 {
		t.Fatal(e)
	}
	if got := string(<-b.input); got != "a b\\'\\ s " {
		t.Fatalf("incorrect quoting, separator or order: %q", got)
	}
	if e := p.completeUpload(b, first); e == nil {
		t.Fatal("reused batch")
	}
}

func TestInsertPasteModeAtCompletion(t *testing.T) {
	p := &Peer{}
	b := &Block{input: make(chan []byte, 1), ghost: newScreen(80, 25), vt: vt.NewEmulator(80, 25)}
	defer b.ghost.free()
	defer b.vt.Close()
	write := terminalTestWriter(b)
	tr := &transfer{upload: true, path: "/π $x/$(a)[!]*;\\file.png"}
	write("\x1b[?2004h")
	if err := p.completeUpload(b, tr); err != nil {
		t.Fatal(err)
	}
	if got := string(<-b.input); got != "\x1b[200~/π\\ \\$x/\\$\\(a\\)\\[\\!\\]\\*\\;\\\\file.png \x1b[201~" {
		t.Fatalf("incorrect paste framing: %q", got)
	}
	for _, path := range []string{"", "/bad\nname", "/bad\x1b[201~", "/bad\xff"} {
		tr.path = path
		if err := p.completeUpload(b, tr); err == nil || len(b.input) != 0 {
			t.Fatalf("inserted unsafe path %q", path)
		}
	}
}

func TestFailedInsert(t *testing.T) {
	f := setup(t)
	b := &Block{input: make(chan []byte, 2)}
	dir := filepath.Join(t.TempDir(), "transfer")
	tr := &transfer{upload: true, path: filepath.Join(dir, "x"), size: 2}
	if e := f.p.reserveUpload(b, tr, M{"batch": "b", "index": float64(0), "count": float64(2)}); e != nil {
		t.Fatal(e)
	}
	if e := tr.receive(bytes.NewReader([]byte("hello"))); e == nil {
		t.Fatal("oversized upload")
	}
	if e := tr.receive(bytes.NewReader([]byte("h"))); e == nil {
		t.Fatal("short upload")
	}
	if _, e := os.Stat(tr.path); !os.IsNotExist(e) {
		t.Fatal("left a partial file")
	}
	if e := tr.receive(bytes.NewReader([]byte("ok"))); e != nil {
		t.Fatal(e)
	}
	if e := f.p.completeUpload(b, tr); e != nil {
		t.Fatal(e)
	}
	f.d.Lock()
	f.d.releasePeer(f.p)
	f.d.Unlock()
	if len(b.input) != 0 {
		t.Fatal("inserted after disconnect")
	}
	if _, e := os.Stat(tr.path); !os.IsNotExist(e) {
		t.Fatal("left a staged file")
	}
}
