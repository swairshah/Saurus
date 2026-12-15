package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestServerLogTail(t *testing.T) {
	dir := t.TempDir()
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{"1\n2\n3\n", "1\n2\n3", "1\n\n3\n", "1\n" + strings.Repeat("x", 65537) + "\n3"} {
		file := filepath.Join(dir, "server.log")
		if err := os.WriteFile(file, []byte(s), 0600); err != nil {
			t.Fatal(err)
		}
		var out strings.Builder
		if e := readLogs(map[string]string{"--state-dir": dir, "-n": "2"}, &out); e != nil {
			t.Fatal(e)
		}
		if out.String() != s[2:] {
			t.Fatalf("expected two lines, got %d bytes", out.Len())
		}
	}
}

func TestServerLogSizeAndRotation(t *testing.T) {
	for size, want := range map[string]int64{"0": 0, "512": 512, "1MiB": 1048576, "25kb": 25000} {
		if n, e := parseLogSize(size); n != want || e != nil {
			t.Fatal(size, n, e)
		}
	}
	for _, v := range []string{"-1", "20xyz", "1.5", "9223372036854775807GiB"} {
		if _, e := parseLogSize(v); e == nil {
			t.Fatal(v)
		}
	}
	dir := t.TempDir()
	if e := os.Chmod(dir, 0700); e != nil {
		t.Fatal(e)
	}
	out := &detachedLog{maxBytes: 8}
	if e := out.reopen(dir); e != nil {
		t.Fatal(e)
	}
	defer func() { out.file.Close() }()
	for _, line := range []string{"one\n", "two\n", "last\n"} {
		if _, err := out.Write([]byte(line)); err != nil {
			t.Fatal(err)
		}
	}
	file := filepath.Join(dir, "server.log")
	if data, e := os.ReadFile(file); e != nil || string(data) != "last\n" {
		t.Fatalf("log: %v %q", e, data)
	}
	if e := os.Rename(file, file+".old"); e != nil {
		t.Fatal(e)
	}
	if e := os.Symlink(file+".old", file); e != nil {
		t.Fatal(e)
	}
	if err := out.reopen(dir); err == nil {
		t.Fatal("followed symlink")
	}
}
