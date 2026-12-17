package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
)

// Re-authorize the exact saved command with the current rules. In particular
// an edit to drop a flag must not turn an old snapshot into a different job.
func (saved *savedProgram) authorized(book *resumeBook) bool {
	if saved == nil || !resumeArgvOK(saved.Command) || !checkedFile(saved.ProgramPath) || !filepath.IsAbs(saved.Cwd) {
		return false
	}
	if saved.Review != "" && (!saved.validReview() || reviewLauncher(saved.Review) == "") {
		return false
	}
	info, e := os.Stat(saved.Cwd)
	if e != nil || !info.IsDir() {
		return false
	}
	program := saved.Command[0]
	if filepath.IsAbs(program) {
		if saved.ProgramPath != program {
			return false
		}
	} else if filepath.Base(saved.ProgramPath) != program {
		return false
	}
	for _, entry := range book.active {
		if str(entry, "name") != saved.Rule {
			continue
		}
		rule := obj(entry, "rule")
		if !ruleDirectory(rule, saved.Cwd) {
			return false
		}
		for _, v := range saved.Env {
			key, value, ok := strings.Cut(v, "=")
			if !ok || !allowedResumeEnv(rule, key) || len(value) > 16384 || strings.ContainsRune(value, 0) {
				return false
			}
		}
		if saved.Detected && rule["run"] != nil {
			return flag(rule, "detect", false) && slices.Equal(resumeWords(rule["run"]), saved.Command) &&
				saved.FixedRule == fmt.Sprintf("%x", sha256.Sum256(encoded(rule)))
		}
		if saved.FixedRule != "" {
			return false
		}
		names := resumeWords(list(rule, "command")[0])
		if !slices.Contains(names, program) && !slices.Contains(names, filepath.Base(program)) {
			return false
		}
		var effective []string
		var reason string
		if saved.Detected {
			effective, reason = detectCommand(rule, program, saved.Command, saved.Cwd)
		} else {
			effective, reason = reportCommand(rule, saved.Command, saved.Command, saved.Cwd)
		}
		return reason == "" && slices.Equal(effective, saved.Command)
	}
	return false
}

// The login shell only runs a constant command. Its child applies the
// selected environment and replaces itself with the approved program.
// The shell must not inherit those overrides when the job exits.
const restartVariable = "SAURUS_RESTART_PROGRAM"

func resumeShellArgs(shell, helper string) []string {
	switch filepath.Base(shell) {
	case "fish":
		return []string{shell, "-lic", `$argv[2] __resume; set -e SAURUS_RESTART_PROGRAM; exec $argv[1] -l`, "--", shell, helper}
	case "nu":
		return []string{shell, "-lic", `let helper = ($env.SAURUS_RESTART_PROGRAM | from json).helper; run-external $helper __resume; hide-env SAURUS_RESTART_PROGRAM; exec $nu.current-exe --login`}
	default:
		flag := "-ic"
		if name := filepath.Base(shell); name == "bash" || name == "zsh" {
			flag = "-lic"
		}
		return []string{shell, flag, `trap 'unset SAURUS_RESTART_PROGRAM; exec "$0" -l' EXIT; trap ':' INT; "$1" __resume`, shell, helper}
	}
}

func execResumeProgram() error {
	var saved savedProgram
	err := json.Unmarshal([]byte(os.Getenv(restartVariable)), &saved)
	if err != nil || os.Geteuid() == 0 || !resumeArgvOK(saved.Command) || !checkedFile(saved.ProgramPath) || !filepath.IsAbs(saved.Cwd) {
		return fmt.Errorf("invalid restart request")
	}
	if err = os.Chdir(saved.Cwd); err != nil {
		return err
	}
	os.Unsetenv(restartVariable)
	for _, pair := range saved.Env {
		key, value, ok := strings.Cut(pair, "=")
		if !ok || !resumeEnvKey.MatchString(key) || reservedResumeEnv(key) {
			return fmt.Errorf("invalid restart environment")
		}
		if err = os.Setenv(key, value); err != nil {
			return err
		}
	}
	if saved.Review != "" {
		return saved.execReview()
	}
	return syscall.Exec(saved.ProgramPath, saved.Command, os.Environ())
}

func (d *Server) resumeOptions(saved *savedProgram) M {
	if saved == nil || d.configError != "" || d.config == nil || os.Geteuid() == 0 || !saved.authorized(&d.config.resume) {
		return M{}
	}
	sh := first(os.Getenv("SHELL"), "/bin/sh")
	if !resumeShell(sh) || !checkedFile(sh) {
		return M{}
	}
	return M{"cwd": saved.Cwd, "shell": sh, "resumeProgram": saved}
}

// Write each snapshot atomically, including the one which consumes pending
// restart entries before any program can start.
func writeSnapshot(data []byte) error {
	file, err := os.CreateTemp(stateDir(), ".state-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, err = file.Write(data)
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(file.Name(), filepath.Join(stateDir(), "state.json"))
}
