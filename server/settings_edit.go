package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
)

type settingsEdit struct {
	path          string
	before, after []byte
	mode          os.FileMode
}

func inspectSettings(path string) (settingsEdit, error) {
	edit := settingsEdit{path: path, mode: 0600}
	st, e := os.Lstat(path)
	if os.IsNotExist(e) {
		return edit, nil
	}
	if e != nil {
		return edit, e
	}
	if !st.Mode().IsRegular() || st.Size() > 4<<20 {
		return edit, fmt.Errorf("unsupported settings file %s", path)
	}
	edit.mode = st.Mode().Perm()
	edit.before, e = os.ReadFile(path)
	return edit, e
}
func (e settingsEdit) write() error {
	current, err := inspectSettings(e.path)
	if err != nil {
		return err
	}
	if !bytes.Equal(current.before, e.before) || (current.before == nil) != (e.before == nil) {
		return fmt.Errorf("file changed during setup: %s", e.path)
	}
	if e.after == nil {
		if e.before == nil {
			return nil
		}
		return os.Remove(e.path)
	}
	dir := filepath.Dir(e.path)
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".saurus-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(e.after); err == nil {
		err = f.Chmod(e.mode)
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if e.before == nil {
		return os.Link(f.Name(), e.path)
	}
	return os.Rename(f.Name(), e.path)
}

func applySettings(edits []settingsEdit) error {
	var e error
	for i, edit := range edits {
		if e = edit.write(); e != nil {
			for j := i - 1; j >= 0; j-- {
				back := edits[j]
				back.before, back.after = back.after, back.before
				if rollback := back.write(); rollback != nil {
					e = fmt.Errorf("%w, rollback failed for %s: %v", e, back.path, rollback)
				}
			}
			return e
		}
	}
	return nil
}
