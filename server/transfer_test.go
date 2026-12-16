package main

import (
	"archive/tar"
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestArchiveTransactions(t *testing.T) {
	lab := t.TempDir()
	source, dest := filepath.Join(lab, "source"), filepath.Join(lab, "dest")
	for _, dir := range []string{source, dest} {
		if e := os.MkdirAll(dir, 0700); e != nil {
			t.Fatal(e)
		}
	}
	os.WriteFile(filepath.Join(source, "sample"), []byte("ok"), 0640)
	os.WriteFile(filepath.Join(source, "z"), []byte("ok"), 0600)
	os.WriteFile(filepath.Join(dest, "sample"), []byte("original"), 0600)
	os.Mkdir(filepath.Join(dest, "z"), 0700)
	plan, e := planArchive(source, []string{"*"}, false)
	if e != nil {
		t.Fatal(e)
	}
	var stream bytes.Buffer
	if e := plan.send(&stream); e != nil {
		t.Fatal(e)
	}
	tr := transfer{path: dest, archive: true, upload: true, entries: len(plan.entries), roots: plan.roots, size: plan.size}
	for _, data := range [][]byte{stream.Bytes()[:250], stream.Bytes()} {
		if e := tr.receive(bytes.NewReader(data)); e == nil {
			t.Fatal("accepted incomplete or conflicting copy")
		}
		contents, _ := os.ReadFile(filepath.Join(dest, "sample"))
		if string(contents) != "original" {
			t.Fatal("overwrote destination on failed transfer")
		}
	}
	if e := os.Remove(filepath.Join(dest, "z")); e != nil {
		t.Fatal(e)
	}
	if e := tr.receive(bytes.NewReader(stream.Bytes())); e != nil {
		t.Fatal(e)
	}
	contents, _ := os.ReadFile(filepath.Join(dest, "sample"))
	if string(contents) != "ok" {
		t.Fatal("missing file")
	}
}
func TestDropPreservesRacingDestinations(t *testing.T) {
	source, dest := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(source, "report.pdf"), []byte("payload"), 0600); err != nil {
		t.Fatal(err)
	}
	plan, err := planArchive(source, []string{"report.pdf"}, false)
	if err != nil {
		t.Fatal(err)
	}
	var stream bytes.Buffer
	if err := plan.send(&stream); err != nil {
		t.Fatal(err)
	}
	tr := transfer{archive: true, upload: true, exclusive: true, entries: 1, roots: 1, size: plan.size}
	for _, name := range []string{"file", "directory", "dangling-link", "interrupted", "new"} {
		tr.path = filepath.Join(dest, name)
		data := stream.Bytes()
		switch name {
		case "file":
			err = os.WriteFile(tr.path, []byte("keep me"), 0600)
		case "directory":
			err = os.Mkdir(tr.path, 0700)
		case "dangling-link":
			err = os.Symlink("missing", tr.path)
		case "interrupted":
			data = data[:514]
		}
		if err != nil {
			t.Fatal(err)
		}
		if got := tr.receive(bytes.NewReader(data)); (got == nil) != (name == "new") {
			t.Fatalf("received %s: %v", name, got)
		}
	}
	for name, want := range map[string]string{"file": "keep me", "new": "payload"} {
		got, err := os.ReadFile(filepath.Join(dest, name))
		if err != nil || string(got) != want {
			t.Fatal(name, err, string(got))
		}
	}
	if target, _ := os.Readlink(filepath.Join(dest, "dangling-link")); target != "missing" {
		t.Fatal(target)
	}
	if items, err := os.ReadDir(filepath.Join(dest, "directory")); err != nil || len(items) != 0 {
		t.Fatal(items, err)
	}
	if items, err := os.ReadDir(dest); err != nil || len(items) != 4 {
		t.Fatal(items, err)
	}
}

func TestArchiveRejectsUnsafeNames(t *testing.T) {
	for _, name := range []string{"../outside", "a/../../outside", "/absolute", "link/target"} {
		var data bytes.Buffer
		out := tar.NewWriter(&data)
		out.WriteHeader(&tar.Header{Name: "link", Typeflag: tar.TypeSymlink, Linkname: ".."})
		out.WriteHeader(&tar.Header{Name: name, Typeflag: tar.TypeReg, Mode: 0644})
		out.Close()
		dir := t.TempDir()
		tr := transfer{archive: true, path: dir, entries: 2, roots: 2}
		if e := tr.receive(&data); e == nil {
			t.Fatalf("accepted %s", name)
		}
		if found, _ := os.ReadDir(dir); len(found) != 0 {
			t.Fatal("staged data left behind")
		}
	}
}
func TestArchiveIsolatedFromShell(t *testing.T) {
	f := setup(t)
	f.create()
	key := str(f.call("session.new_block", M{"flavor": files + ".fs"}), "block_id")
	for _, method := range []string{"session.move_block", "client.key", "data.connect", "block.method"} {
		if _, e := f.d.call(f.p, method, M{"block_id": key, "method": "reset"}); e == nil {
			t.Fatal(method)
		}
	}
	f.d.Lock()
	f.d.releasePeer(f.p)
	f.d.Unlock()
	if len(list(f.call("session.list_blocks", M{}), "blocks")) != 1 {
		t.Fatal("temporary block survived disconnect")
	}
}
