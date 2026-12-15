package main

import (
	"bytes"
	"encoding/binary"

	"golang.org/x/sys/unix"
)

// KERN_PROCARGS2 begins with argc, the executable path and NUL padding.
// Consume exactly argc entries so an empty argument cannot become an env key.
func resumeProcessArgs(pid int, keep map[string]bool) ([]string, map[string]string) {
	raw, err := unix.SysctlRaw("kern.procargs2", pid)
	if err != nil || len(raw) < 5 {
		return nil, nil
	}
	defer clear(raw)
	n := int(binary.NativeEndian.Uint32(raw[:4]))
	if n < 1 || n > 512 {
		return nil, nil
	}
	_, raw, ok := bytes.Cut(raw[4:], []byte{0})
	if !ok {
		return nil, nil
	}
	raw = bytes.TrimLeft(raw, "\x00")
	if len(keep) == 0 {
		n = min(n, displayArgLimit)
	}
	argv := make([]string, 0, n)
	for range n {
		var arg []byte
		arg, raw, ok = bytes.Cut(raw, []byte{0})
		if !ok {
			return nil, nil
		}
		argv = append(argv, string(arg))
	}
	if len(keep) == 0 {
		return argv, nil
	}
	return argv, resumeEnvironment(raw, keep)
}
