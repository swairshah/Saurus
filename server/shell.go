package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Commands travel as positional arguments. Shell metacharacters, empty
// parameters and the spelling of the executable must survive startup.
func shellCommand(sh string, argv []string, opts M, marker string) ([]string, error) {
	interactive := flag(opts, "interactive", false)
	if sh == "none" {
		if interactive {
			return nil, fmt.Errorf("--interactive requires a command run through a shell")
		}
		return argv, nil
	}
	sh = first(sh, os.Getenv("SHELL"), "/bin/sh")
	flags := "-"
	if flag(opts, "login", true) {
		flags += "l"
	}
	if interactive {
		flags += "i"
	}
	flags += "c"
	preamble := ""
	if marker != "" {
		preamble = "printf '" + marker + "'; "
	}
	var cmd []string
	switch filepath.Base(sh) {
	case "fish":
		cmd = []string{sh, flags, preamble + "exec $argv", "--"}
	case "tcsh", "csh":
		cmd = []string{sh, flags, preamble + "exec $argv:q"}
	default:
		cmd = []string{sh, flags, preamble + `exec "$@"`, sh}
	}
	if env := obj(opts, "env"); len(env) > 0 {
		// Apply overrides again after startup files. Use a fixed executable and
		// separate arguments so startup cannot reinterpret values as shell code.
		cmd = append(cmd, "/usr/bin/env")
		for k, v := range env {
			if k == "" || strings.ContainsAny(k, "=\x00") {
				return nil, fmt.Errorf("invalid environment key")
			}
			if v == false {
				cmd = append(cmd, "-u", k)
			}
		}
		cmd = append(cmd, "--")
		for k, v := range env {
			if v != false {
				cmd = append(cmd, k+"="+fmt.Sprint(v))
			}
		}
	}
	return append(cmd, argv...), nil
}

// Suppress login banners for rex.exec.session. Preserve at most one partial
// delimiter between reads, independently of the user's max_bytes setting.
type afterStartup struct {
	target  io.Writer
	marker  []byte
	pending []byte
}

func (g *afterStartup) Write(data []byte) (int, error) {
	if len(g.marker) == 0 {
		return g.target.Write(data)
	}
	n := len(data)
	joined := append(g.pending, data...)
	i := bytes.Index(joined, g.marker)
	if i < 0 {
		g.pending = append(g.pending[:0], joined[max(0, len(joined)-len(g.marker)+1):]...)
		return n, nil
	}
	rest := joined[i+len(g.marker):]
	g.marker, g.pending = nil, nil
	if len(rest) == 0 {
		return n, nil
	}
	_, err := g.target.Write(rest)
	return n, err
}
