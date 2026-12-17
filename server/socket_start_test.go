package main

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

func TestAutostartPreservesSocketError(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "saurus-dial-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	// A loop reliably produces an inaccessible socket path even under root.
	// Block daemon launch in case autostart incorrectly tries to run the test binary.
	path := filepath.Join(dir, "sock")
	if err := os.Symlink("sock", path); err != nil {
		t.Fatal(err)
	}
	state := filepath.Join(dir, "state")
	if err := os.WriteFile(state, nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SAURUS_SOCKET", path)
	t.Setenv("SAURUS_HOME", state)
	for _, auto := range []bool{true, false} {
		if _, err := dial(auto); !errors.Is(err, syscall.ELOOP) {
			t.Fatalf("autostart=%t: wanted socket error, got %v", auto, err)
		}
	}
}
