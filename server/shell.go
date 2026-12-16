package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Commands travel as positional arguments. Shell metacharacters, empty
// parameters and the spelling of the executable must survive startup.
func shellCommand(sh string, argv []string, opts M) ([]string, error) {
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
	var cmd []string
	switch filepath.Base(sh) {
	case "fish":
		cmd = []string{sh, flags, "exec $argv", "--"}
	case "tcsh", "csh":
		cmd = []string{sh, flags, "exec $argv:q"}
	default:
		cmd = []string{sh, flags, `exec "$@"`, sh}
	}
	if env := obj(opts, "env"); len(env) > 0 {
		args, err := envArgs(env)
		if err != nil {
			return nil, err
		}
		cmd = append(cmd, "/usr/bin/env")
		cmd = append(cmd, args...)
	}
	return append(cmd, argv...), nil
}

func envArgs(env M) ([]string, error) {
	var cmd []string
	for k, v := range env {
		if k == "" || strings.ContainsAny(k, "=\x00") {
			return nil, fmt.Errorf("invalid environment key")
		}
		if v == false || v == nil {
			cmd = append(cmd, "-u", k)
		}
	}
	cmd = append(cmd, "--")
	for k, v := range env {
		if v != false && v != nil {
			cmd = append(cmd, k+"="+fmt.Sprint(v))
		}
	}
	return cmd, nil
}
