//go:build darwin && cgo

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAudioInstallStaging(t *testing.T) {
	src := "../.build/" + driverName
	if _, err := os.Stat(src); os.IsNotExist(err) {
		t.Skip("scripts/audio-driver.sh builds the private HAL test bundle")
	}
	_, digest, err := readDriver(src)
	if err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(t.TempDir(), "HAL")
	if changed, e := stageDriver(src, directory, digest, true); !changed || e != nil {
		t.Fatal(changed, e)
	}
	if _, e := os.Stat(directory); !os.IsNotExist(e) {
		t.Fatal("dry run made changes")
	}
	if _, e := stageDriver(src, directory, "wrong hash", false); e == nil {
		t.Fatal("accepted foreign driver")
	}
	for _, expect := range []bool{true, false} {
		changed, e := stageDriver(src, directory, digest, false)
		if e != nil || changed != expect {
			t.Fatal("install", changed, e)
		}
	}
	dest := filepath.Join(directory, driverName)
	if _, got, e := readDriver(dest); e != nil || got != digest {
		t.Fatal("staged files differ", got, e)
	}
	if e := os.WriteFile(filepath.Join(dest, driverFiles[0]), []byte("changed"), 0644); e != nil {
		t.Fatal(e)
	}
	if _, e := stageDriver(src, directory, digest, false); e == nil {
		t.Fatal("overwrote damaged driver")
	}
}
