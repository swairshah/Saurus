package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"
)

func TestDropLiteralPathsAndDuplicateNames(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"notes[1]*", "notes1-private"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(name), 0600); err != nil {
			t.Fatal(err)
		}
	}
	plan, err := planSources(dir, []string{"notes[1]*"}, true, true)
	if err != nil || len(plan.entries) != 1 || plan.entries[0].header.Name != "notes[1]*" {
		t.Fatal(plan, err)
	}
	var wire, payload bytes.Buffer
	if err = plan.sendProgress(&wire, &payload); err != nil || payload.String() != "notes[1]*" {
		t.Fatal(err, payload.String())
	}
	if err = os.Rename(filepath.Join(dir, "notes1-private"), filepath.Join(dir, "notes[1]*")); err != nil {
		t.Fatal(err)
	}
	if err = plan.send(&wire); err == nil {
		t.Fatal("read a replacement file")
	}
	entries := []any{M{"name": "Re\u0301port.pdf"}, M{"name": "RÉPORT 2.pdf"}, M{"name": "a.dir"}, M{"name": ".env"}}
	for _, tc := range []struct {
		name, want string
		folder     bool
	}{
		{"Réport.pdf", "Réport 3.pdf", false}, {".env", ".env 2", false}, {"a.dir", "a.dir 2", true}, {"notes", "notes", false},
	} {
		if got, err := distinctDropName(tc.name, tc.folder, entries); err != nil || got != tc.want {
			t.Fatal(tc, got, err)
		}
	}
	name := strings.Repeat("界", 83) + ".txt"
	next, err := distinctDropName(name, false, []any{M{"name": name}})
	if err != nil || !strings.HasSuffix(next, " 2.txt") || !utf8.ValidString(next) || len(next) > 255 {
		t.Fatal(next, err)
	}
}
