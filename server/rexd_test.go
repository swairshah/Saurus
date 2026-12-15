package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRexdProfile(t *testing.T) {
	root := t.TempDir()
	t.Setenv("SAURUS_HOME", root)
	t.Setenv("SAURUS_CONFIG", filepath.Join(root, "init.lua"))
	if rexdContext("/bin/sh") != nil {
		t.Fatal("unexpected Rex context in an unconfigured server")
	}
	env := rexdEnv()
	for _, key := range []string{"XDG_DATA_HOME", "XDG_STATE_HOME", "REXD_REX"} {
		if !filepath.IsAbs(env[key]) || !strings.HasPrefix(env[key], root+string(os.PathSeparator)) {
			t.Fatalf("not private to server: %s", key)
		}
	}
	for range 2 {
		if err := rexdLink(env["REX_BIN_DIR"]); err != nil {
			t.Fatal(err)
		}
	}
	if rexdContext("/bin/sh") != nil {
		t.Fatal("setup without config")
	}
	if err := os.WriteFile(filepath.Join(root, "rexd.lua"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	shell := rexdContext("/bin/sh")
	if len(shell) != 1 || shell["REX_BIN_DIR"] != env["REX_BIN_DIR"] {
		t.Fatalf("unexpected shell overrides: %v", shell)
	}
	helper := filepath.Join(env["XDG_DATA_HOME"], "rexd", "plugins", "sample", "bin", "command")
	if rexdContext(helper)["XDG_STATE_HOME"] != env["XDG_STATE_HOME"] {
		t.Fatal("missing plugin state")
	}
	if err := os.Remove(env["REXD_REX"]); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(env["REXD_REX"], []byte("existing"), 0600); err != nil {
		t.Fatal(err)
	}
	if rexdLink(env["REX_BIN_DIR"]) == nil {
		t.Fatal("overwrote existing file")
	}
}
