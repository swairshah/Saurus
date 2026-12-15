//go:build darwin && cgo

package main

import (
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"

	"golang.org/x/sys/unix"
)

const (
	halDirectory = "/Library/Audio/Plug-Ins/HAL"
	driverName   = "SaurusAudio.driver"
)

// scripts/build.sh pins the hashes of all three files. In particular, an
// ad-hoc signature alone cannot authorize a different --from payload.
var driverDigest string
var driverFiles = []string{"Contents/Info.plist", "Contents/MacOS/SaurusAudio", "Contents/_CodeSignature/CodeResources"}

func readDriver(path string) ([][]byte, string, error) {
	root, err := os.OpenRoot(path)
	if err != nil {
		return nil, "", err
	}
	defer root.Close()
	digest := sha256.New()
	var data [][]byte
	for _, name := range driverFiles {
		stat, e := root.Lstat(name)
		if e != nil {
			return nil, "", e
		}
		if !stat.Mode().IsRegular() || stat.Size() > 8<<20 {
			return nil, "", fmt.Errorf("unexpected driver file %s", name)
		}
		file, e := root.Open(name)
		if e != nil {
			return nil, "", e
		}
		bytes, e := io.ReadAll(io.LimitReader(file, (8<<20)+1))
		file.Close()
		if e != nil {
			return nil, "", e
		}
		if len(bytes) == 0 || len(bytes) > 8<<20 {
			return nil, "", fmt.Errorf("invalid driver file %s", name)
		}
		fmt.Fprintf(digest, "%x\n", sha256.Sum256(bytes))
		data = append(data, bytes)
	}
	return data, fmt.Sprintf("%x", digest.Sum(nil)), nil
}

func verifyDriver(path string) error {
	cmd := exec.Command("/usr/bin/codesign", "--verify", "--strict", "-R=identifier \"local.saurus.audio\"", path)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("driver verification failed: %s: %w", out, err)
	}
	return nil
}

// Build the exact bundle from verified in-memory bytes. A second installation
// with identical contents never restarts Core Audio.
func stageDriver(src, directory, expected string, dry bool) (bool, error) {
	data, digest, err := readDriver(src)
	if err != nil {
		return false, err
	}
	if expected == "" || digest != expected {
		return false, fmt.Errorf("driver does not match this Saurus build")
	}
	dest := filepath.Join(directory, driverName)
	flags := uint32(unix.RENAME_EXCL)
	if info, e := os.Lstat(dest); e == nil {
		if !info.IsDir() {
			return false, fmt.Errorf("unexpected destination %s", dest)
		}
		if err = verifyDriver(dest); err != nil {
			return false, err
		}
		_, existing, e := readDriver(dest)
		if e != nil {
			return false, e
		}
		if existing == digest {
			return false, nil
		}
		flags = unix.RENAME_SWAP
	} else if !os.IsNotExist(e) {
		return false, e
	}
	if dry {
		return true, verifyDriver(src)
	}
	if err = os.MkdirAll(directory, 0755); err != nil {
		return false, err
	}
	stage, err := os.MkdirTemp(directory, ".saurus-audio-")
	if err != nil {
		return false, err
	}
	defer os.RemoveAll(stage)
	bundle := filepath.Join(stage, driverName)
	for i, name := range driverFiles {
		target := filepath.Join(bundle, name)
		if err = os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			return false, err
		}
		mode := os.FileMode(0644)
		if i == 1 {
			mode = 0755
		}
		if err = os.WriteFile(target, data[i], mode); err != nil {
			return false, err
		}
		if err = os.Chmod(target, mode); err != nil {
			return false, err
		}
	}
	for _, name := range []string{"", "Contents", "Contents/MacOS", "Contents/_CodeSignature"} {
		if err = os.Chmod(filepath.Join(bundle, name), 0755); err != nil {
			return false, err
		}
	}
	if err = verifyDriver(bundle); err != nil {
		return false, err
	}
	if err = unix.RenamexNp(bundle, dest, flags); err != nil {
		return false, err
	}
	return true, nil
}

func installAudioDriver(options map[string]string) error {
	dry := options["--dry-run"] == "true"
	if _, ok := options["--dry-run"]; ok && !dry {
		return fmt.Errorf("use --dry-run without a value")
	}
	src := options["--from"]
	if src == "" {
		binary, err := os.Executable()
		if err != nil {
			return err
		}
		binary, err = filepath.EvalSymlinks(binary)
		if err != nil {
			return err
		}
		src = filepath.Join(filepath.Dir(binary), "..", "Resources", driverName)
	}
	if !dry && os.Geteuid() != 0 {
		return fmt.Errorf("installing both virtual devices requires sudo saurus microphone install and briefly interrupts system audio")
	}
	changed, err := stageDriver(src, halDirectory, driverDigest, dry)
	if err != nil {
		return err
	}
	if !changed {
		fmt.Println("Saurus audio driver is up to date.")
		return nil
	}
	if dry {
		fmt.Printf("Would install %s and restart Core Audio.\n", filepath.Join(halDirectory, driverName))
		return nil
	}
	if err = exec.Command("/usr/bin/killall", "-TERM", "coreaudiod").Run(); err != nil {
		return fmt.Errorf("installed driver, restart macOS to load it: %w", err)
	}
	fmt.Println("Installed Saurus Microphone and Saurus Speaker.")
	return nil
}
