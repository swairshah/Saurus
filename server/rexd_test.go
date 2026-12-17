package main

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestRexdTempLink(t *testing.T) {
	original := t.TempDir()
	t.Setenv("TMPDIR", original)
	d := &Server{}
	defer d.removeRexdTempLink()
	short, err := d.rexdTemp()
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "darwin" {
		if short != "" || d.rexdTempLink != "" {
			t.Fatal("non-Mac terminals must keep their original temporary directory")
		}
		return
	}
	if len(short) > 20 || short == "" {
		t.Fatalf("expected a short alias, got %q", short)
	}
	if again, err := d.rexdTemp(); err != nil || again != short {
		t.Fatal("agent and TUI need the same socket directory")
	}
	if err := os.WriteFile(filepath.Join(short, "keep"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	d.removeRexdTempLink()
	if _, err := os.Lstat(short); !os.IsNotExist(err) {
		t.Fatal("alias still exists after shutdown")
	}
	if _, err := os.Stat(filepath.Join(original, "keep")); err != nil {
		t.Fatal("temporary files must outlive the alias", err)
	}
}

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

func TestBackgroundRexdOnlyAcceptsLocalSocket(t *testing.T) {
	d := &Server{}
	if !localMethod("saurus.rexd") {
		t.Fatal("remote access to the plugin manager")
	}
	for _, p := range []*Peer{nil, {}, {local: M{}, origin: "https://site.example"}, {remote: &transportPeer{}, local: M{}}} {
		_, err := d.call(p, "saurus.rexd", M{"operation": "on"})
		if e, ok := err.(*requestError); !ok || e.code != "forbidden" {
			t.Fatal("non-local plugin request", err)
		}
	}
}

func TestBackgroundRexdProfileIsolation(t *testing.T) {
	root := t.TempDir()
	t.Setenv("SAURUS_HOME", root)
	t.Setenv("SAURUS_SOCKET", filepath.Join(root, "custom.sock"))
	t.Setenv("SAURUS_CONFIG", filepath.Join(root, "init.lua"))
	local := &Peer{local: M{"transport": "unix"}}
	m := &rexdManager{}
	defer m.close()
	if err := os.MkdirAll(filepath.Dir(rexdState("state.json")), 0700); err != nil {
		t.Fatal(err)
	}
	for _, settings := range []M{
		{"server": "unix:///elsewhere", "rex_config": configPath()},
		{"server": "unix://" + socketPath(), "rex_config": "other.lua"},
	} {
		if err := writeUnit(rexdState("state.json"), encoded(M{"settings": settings})); err != nil {
			t.Fatal(err)
		}
		if _, err := m.control(local, "on"); err == nil || !strings.Contains(err.Error(), "different socket") {
			t.Fatal("should not start a daemon for another profile", err)
		}
		if _, err := os.Stat(rexdMarker()); !os.IsNotExist(err) {
			t.Fatal("unexpected persistent opt-in", err)
		}
	}
	if err := writeUnit(rexdMarker(), []byte("enabled\n")); err != nil {
		t.Fatal(err)
	}
	m.restore()
	state, err := m.control(local, "status")
	if err != nil || !m.enabled || m.child != nil || state["state"] != "retrying" || str(state, "error") == "" {
		t.Fatal("unavailable configured service should be retryable", state, err)
	}
	if _, err = m.control(local, "off"); err != nil {
		t.Fatal(err)
	}
	m.refresh()
	if m.enabled || m.child != nil || m.issue != "" {
		t.Fatal("retained disabled daemon")
	}
	if _, err = os.Stat(rexdMarker()); !os.IsNotExist(err) {
		t.Fatal("opt-in not removed", err)
	}
}

func TestBackgroundRexdDoesNotInheritTerminalContext(t *testing.T) {
	t.Setenv("REX_BLOCK", "wrong")
	t.Setenv("SAURUS_BLOCK", "wrong")
	t.Setenv("REX_SERVER", "wrong")
	t.Setenv("REX_CONFIG", "wrong")
	env := rexdEnvironment(map[string]string{"REX_CONFIG": "correct"})
	var count int
	for _, pair := range env {
		name, value, _ := strings.Cut(pair, "=")
		switch name {
		case "REX_BLOCK", "SAURUS_BLOCK", "REX_SERVER":
			t.Fatalf("inherited %s", name)
		case "REX_CONFIG":
			if value != "correct" {
				t.Fatal("wrong profile")
			}
			count++
		}
	}
	if count != 1 || os.Getenv("REX_CONFIG") != "wrong" {
		t.Fatal("parent or child environment corrupted")
	}
}
