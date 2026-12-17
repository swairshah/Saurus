package main

import (
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
)

func TestListDirFiltersBeforeLimit(t *testing.T) {
	root := t.TempDir()
	b := &Block{Cwd: root}
	if err := os.Mkdir(filepath.Join(root, "Demo"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "Demo.txt"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	for name, target := range map[string]string{"dir link": "Demo", "file link": "Demo.txt", "broken": "absent", "loop": "loop"} {
		if err := os.Symlink(target, filepath.Join(root, name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := unix.Mkfifo(filepath.Join(root, "pipe"), 0600); err != nil {
		t.Fatal(err)
	}
	for path, expected := range map[string]string{"Demo/": "ok", "dir link/": "ok", "file link": "not_dir", "broken": "missing", "pipe": "not_dir"} {
		got, err := b.listDir(M{"path": path})
		if err != nil || got["status"] != expected || got["path"] != filepath.Join(root, path) {
			t.Fatal(path, got, err)
		}
	}
	got, err := b.listDir(M{"path": root + "//", "prefix": "DeMo", "limit": 1.0})
	if err != nil || got["path"] != root || got["truncated"] != false || !reflect.DeepEqual(got["entries"], []M{{"name": "Demo"}}) {
		t.Fatal(got, err)
	}
	got, err = b.listDir(M{"files": true})
	if err != nil {
		t.Fatal(err)
	}
	var links []string
	for _, entry := range got["entries"].([]M) {
		if flag(entry, "symlink", false) {
			name := str(entry, "name")
			if name != "dir link" && name != "file link" || flag(entry, "file", false) != (name == "file link") {
				t.Fatal(entry)
			}
			links = append(links, name)
		}
	}
	if len(links) != 2 {
		t.Fatal(links)
	}
}

func TestListDirBoundedResponse(t *testing.T) {
	root := t.TempDir()
	b := &Block{Cwd: root}
	for i := range 180 {
		name := fmt.Sprintf("%03d-%s", i, strings.Repeat("&", 70))
		if err := os.WriteFile(filepath.Join(root, name), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := b.listDir(M{"files": true})
	if err != nil || got["truncated"] != true || len(encoded(got)) > 48<<10 {
		t.Fatalf("truncated %v, response %d bytes, error %v", got["truncated"], len(encoded(got)), err)
	}
	got, err = b.listDir(M{"files": true, "prefix": "17"})
	if err != nil || got["truncated"] != false || len(got["entries"].([]M)) != 10 {
		t.Fatal("unable to narrow the directory", err)
	}
}
