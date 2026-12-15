package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestInsertBatch(t *testing.T) {
	p := &Peer{}
	b := &Block{input: make(chan []byte, 2)}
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
	if string(<-b.input) != "'a' 'b'\\'' s'" {
		t.Fatal("incorrect quote or order")
	}
	if e := p.completeUpload(b, first); e == nil {
		t.Fatal("reused batch")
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
