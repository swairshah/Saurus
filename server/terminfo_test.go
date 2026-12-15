package main

import (
	"bytes"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestGuardHostPatterns(t *testing.T) {
	names, e := hostNames([]byte("EXAMPLE.org\nexample.ORG\nlab # comment\n::1\n"))
	if e != nil || !slices.Equal(names, []string{"::1", "example.org", "lab"}) {
		t.Fatal(names, e)
	}
	if !managedGuard(termGuard(names)) || !managedGuard(termGuard(nil)) {
		t.Fatal("guard could not be recognized")
	}
	if managedGuard(append(termGuard(names), []byte("Host x\n")...)) {
		t.Fatal("changed guard not protected")
	}
	for _, pattern := range []string{"*", "!example.org", "alpha,beta", "a b", "-flag", "[test]", "a*", "x\""} {
		if _, e := hostNames([]byte(pattern)); e == nil {
			t.Errorf("accepted %q", pattern)
		}
	}
}

func TestTerminfoGuardPreservesEdits(t *testing.T) {
	root := t.TempDir()
	p := termPaths{directory: filepath.Join(root, "terminfo"), config: filepath.Join(root, "ssh", "config"), guard: filepath.Join(root, "saurus", "ssh_config"), hosts: filepath.Join(root, "saurus", "hosts")}
	if e := changeTermGuard(p, nil, false, true, M{}); e != nil {
		t.Fatal(e)
	}
	if _, e := os.Stat(p.guard); !os.IsNotExist(e) {
		t.Fatal("dry run wrote a file")
	}
	if e := changeTermGuard(p, nil, false, false, M{}); e != nil {
		t.Fatal(e)
	}
	user := append(termGuard(nil), []byte("# my changes\n")...)
	if e := os.WriteFile(p.guard, user, 0600); e != nil {
		t.Fatal(e)
	}
	for _, remove := range []bool{false, true} {
		if e := changeTermGuard(p, nil, remove, false, M{}); e == nil {
			t.Fatal("changed user-managed file")
		}
		data, e := os.ReadFile(p.guard)
		if e != nil || !bytes.Equal(data, user) || !p.included() {
			t.Fatal("user edits lost")
		}
	}
	if e := os.Remove(p.guard); e != nil {
		t.Fatal(e)
	}
	if e := os.Symlink(p.config, p.guard); e != nil {
		t.Fatal(e)
	}
	if e := changeTermGuard(p, nil, false, false, M{}); e == nil {
		t.Fatal("overwrote symlink")
	}
}
