package main

import (
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
)

type startRequest struct {
	flags []string
	env   M
}

func serverStart(options map[string]string, env M) (*startRequest, error) {
	opts := maps.Clone(options)
	if file := opts["--tailscale-auth-key-file"]; file != "" && file != "-" {
		abs, e := filepath.Abs(expand(file))
		if e != nil {
			return nil, e
		}
		opts["--tailscale-auth-key-file"] = abs
	}
	for _, key := range []string{"--server", "-S", "--json", "--autostart", "--timeout", "--color", "--env", "-v", "--verbose"} {
		delete(opts, key)
	}
	if options["-v"] != "" || options["--verbose"] != "" {
		opts["--log-level"] = first(opts["--log-level"], "debug")
	}
	if addr := first(options["-S"], options["--server"]); addr != "" {
		if listen := opts["--listen"]; listen != "" && addr != listen {
			return nil, fmt.Errorf("conflicting local endpoints")
		}
		opts["--listen"] = addr
	} else if folder := opts["--state-dir"]; folder != "" && opts["--listen"] == "" {
		dir, e := filepath.Abs(expand(folder))
		if e != nil {
			return nil, e
		}
		opts["--listen"] = "unix://" + filepath.Join(dir, "server.sock")
	}
	resolved, err := parseServerOptions(opts)
	if err != nil {
		return nil, err
	}
	launch := &startRequest{env: env}
	for _, key := range slices.Sorted(maps.Keys(opts)) {
		switch key {
		case "--block-dir":
			for _, dir := range resolved.blockDirs {
				launch.flags = append(launch.flags, key+"="+dir)
			}
			continue
		case originFlag:
			for _, pattern := range strings.Split(opts[key], ",") {
				launch.flags = append(launch.flags, key+"="+pattern)
			}
			continue
		case "--config", "--state-dir", "--listen":
			continue // Already resolved to absolute paths in the environment.
		}
		launch.flags = append(launch.flags, key+"="+opts[key])
	}
	for key := range env {
		if key == "" || strings.ContainsAny(key, "=\x00") || key == "SAURUS_SOCKET" || key == "SAURUS_HOME" || key == "SAURUS_CONFIG" || key == "SAURUS_DETACHED" {
			return nil, fmt.Errorf("invalid server environment variable %q", key)
		}
	}
	return launch, nil
}

func startDetached(launch *startRequest) error {
	if launch == nil {
		launch = &startRequest{}
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if err = os.MkdirAll(stateDir(), 0700); err != nil {
		return err
	}
	logFile, err := serverLogFile(stateDir(), os.O_WRONLY|os.O_CREATE|os.O_APPEND)
	if err != nil {
		return err
	}
	defer logFile.Close()
	cmd := exec.Command(exe, append([]string{"server", "run"}, launch.flags...)...)
	cmd.Dir = home()
	cmd.Env = append(os.Environ(), "SAURUS_DETACHED=1")
	for key, val := range launch.env {
		cmd.Env = append(cmd.Env, key+"="+val.(string))
	}
	if slices.Contains(launch.flags, "--tailscale-auth-key-file=-") {
		cmd.Stdin = os.Stdin
	}
	cmd.Stdout, cmd.Stderr = logFile, logFile
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err = cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}
