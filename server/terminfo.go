package main

import (
	"bytes"
	"context"
	_ "embed"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

//go:embed saurus.terminfo
var termSource string

const termName = "xterm-saurus"
const termFallback = "xterm-256color"
const systemGuard = "/etc/ssh/ssh_config.d/50-saurus.conf"
const guardComment = "# Managed by saurus terminfo setup. Use saurus terminfo remove to undo."
const matchTerm = ` exec "/usr/bin/printenv TERM | /usr/bin/grep -qx xterm-saurus"`

type termPaths struct{ directory, config, guard, hosts string }

func localTermPaths(system bool) termPaths {
	if system {
		return termPaths{"/usr/share/terminfo", "", systemGuard, ""}
	}
	root := filepath.Join(first(os.Getenv("XDG_CONFIG_HOME"), filepath.Join(home(), ".config")), "saurus")
	return termPaths{filepath.Join(home(), ".terminfo"), filepath.Join(home(), ".ssh", "config"), filepath.Join(root, "ssh_config"), filepath.Join(root, "terminfo-hosts")}
}

func (t termPaths) header() string {
	return guardComment + "\nInclude \"" + t.guard + "\"\n"
}

var exactHost = regexp.MustCompile(`^[a-zA-Z0-9_:.][a-zA-Z0-9_.:-]{0,252}$`)

func hostNames(data []byte) ([]string, error) {
	var hosts []string
	for line := range strings.Lines(string(data)) {
		name, _, _ := strings.Cut(line, "#")
		name = strings.ToLower(strings.TrimSpace(name))
		if name == "" {
			continue
		}
		if !exactHost.MatchString(name) {
			return nil, fmt.Errorf("invalid terminfo host %q", name)
		}
		hosts = append(hosts, name)
	}
	slices.Sort(hosts)
	return slices.Compact(hosts), nil
}

// Include no variable or destination supplied by the peer in the shell command.
// Only validated literal host names may appear in the host pattern list.
func termGuard(hosts []string) []byte {
	hostsPart := ""
	if len(hosts) > 0 {
		hostsPart = " host *,!" + strings.Join(hosts, ",!")
	}
	return []byte(guardComment + "\nMatch" + hostsPart + matchTerm + "\n    SetEnv TERM=" + termFallback + "\nHost *\n")
}

func readTermEntry(t termPaths) (string, []string) {
	dirs := []string{}
	if custom := os.Getenv("TERMINFO"); custom != "" {
		dirs = append(dirs, custom)
	}
	dirs = append(dirs, t.directory)
	dirs = append(dirs, filepath.SplitList(os.Getenv("TERMINFO_DIRS"))...)
	dirs = append(dirs, "/etc/terminfo", "/lib/terminfo", "/usr/share/terminfo", "/usr/lib/terminfo", "/usr/local/share/terminfo")
	var searched []string
	for _, dir := range dirs {
		if !filepath.IsAbs(dir) || slices.Contains(searched, dir) {
			continue
		}
		searched = append(searched, dir)
		for _, sub := range []string{"x", "78"} {
			path := filepath.Join(dir, sub, termName)
			info, e := os.Stat(path)
			if e != nil || !info.Mode().IsRegular() || info.Size() > 1<<20 || info.Size() < 16 {
				continue
			}
			data, e := os.ReadFile(path)
			if e == nil && len(data) > 12 && ((data[0] == 0x1a && data[1] == 1) || (data[0] == 0x1e && data[1] == 2)) && bytes.HasPrefix(data[12:], []byte(termName+"|")) {
				return path, searched
			}
		}
	}
	return "", searched
}
func guardState(t termPaths, hosts []string) string {
	guard, e := inspectSettings(t.guard)
	if e != nil {
		return "unreadable"
	}
	if guard.before == nil {
		return "missing"
	}
	if !bytes.Equal(guard.before, termGuard(hosts)) {
		return "modified"
	}
	return "current"
}
func (t termPaths) included() bool {
	if t.config == "" {
		// Limit automatic system detection to configurations which include this directory.
		data, _ := os.ReadFile("/etc/ssh/ssh_config")
		for line := range strings.Lines(string(data)) {
			f := strings.Fields(line)
			if len(f) == 0 || strings.HasPrefix(f[0], "#") {
				continue
			}
			if strings.EqualFold(f[0], "Host") || strings.EqualFold(f[0], "Match") {
				break
			}
			if !strings.EqualFold(f[0], "Include") {
				continue
			}
			for _, pat := range f[1:] {
				if ok, _ := filepath.Match(strings.Trim(pat, "\""), t.guard); ok {
					return true
				}
			}
		}
		return false
	}
	c, e := inspectSettings(t.config)
	return e == nil && bytes.HasPrefix(c.before, []byte(t.header()))
}

// The server's PTY path never starts ssh, sources the account's config, or
// contacts a host. Recheck the small managed files on each new terminal.
func terminalType() string {
	if mode := os.Getenv("SAURUS_TERM"); mode != "" && mode != "auto" {
		return mode
	}
	t := localTermPaths(false)
	if entry, _ := readTermEntry(t); entry == "" {
		return termFallback
	}
	edit, e := inspectSettings(t.hosts)
	hosts, parseErr := hostNames(edit.before)
	if e == nil && parseErr == nil && guardState(t, hosts) == "current" && t.included() {
		return termName
	}
	if sys := localTermPaths(true); guardState(sys, nil) == "current" && sys.included() {
		return termName
	}
	return termFallback
}

// Test only a freshly generated guard. Evaluating arbitrary account SSH
// configuration could run user-defined Match exec commands during status.
func probeTermGuard(hosts []string) M {
	ssh, _ := exec.LookPath("ssh")
	report := M{"ssh_client": ssh, "ssh_version": "", "ssh_supports_setenv": false, "guard_works_alone": false}
	if ssh == "" {
		return report
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	version, e := exec.CommandContext(ctx, ssh, "-V").CombinedOutput()
	if e != nil {
		return report
	}
	report["ssh_version"] = strings.TrimSpace(string(version))
	dir, e := os.MkdirTemp("", "saurus-ssh-")
	if e != nil {
		return report
	}
	defer os.RemoveAll(dir)
	file := filepath.Join(dir, "config")
	if os.WriteFile(file, termGuard(hosts), 0600) != nil {
		return report
	}
	host := "test.invalid"
	for slices.Contains(hosts, host) {
		host = "x" + host
	}
	cmd := exec.CommandContext(ctx, ssh, "-G", "-T", "-F", file, host)
	cmd.Env = append(os.Environ(), "TERM="+termName, "SHELL=/bin/sh")
	data, e := cmd.Output()
	report["ssh_supports_setenv"] = e == nil
	report["guard_works_alone"] = e == nil && slices.Contains(strings.Fields(string(data)), "TERM="+termFallback)
	return report
}

func termStatus(t termPaths) (M, error) {
	hostFile, e := inspectSettings(t.hosts)
	if e != nil {
		return nil, e
	}
	hosts, e := hostNames(hostFile.before)
	if e != nil {
		return nil, e
	}
	status := probeTermGuard(hosts)
	entry, searched := readTermEntry(t)
	sys := localTermPaths(true)
	localState, systemState := guardState(t, hosts), guardState(sys, nil)
	include := "added"
	if t.included() {
		include = "already first"
	}
	guarded := ((localState == "current" && include == "already first") || (systemState == "current" && sys.included())) && flag(status, "guard_works_alone", false)
	auto, reason := termFallback, "the "+termName+" entry is not installed on this host"
	if entry != "" {
		reason = "ssh would carry the name to hosts that lack the entry"
		if guarded {
			auto, reason = termName, "the terminal entry and SSH guard are installed"
		}
	}
	mode := os.Getenv("SAURUS_TERM")
	term, why := auto, reason
	if mode != "" && mode != "auto" {
		term, why = mode, "SAURUS_TERM selects this entry"
	}
	result := M{"term": term, "reason": why, "auto_term": auto, "auto_reason": reason, "mode": mode,
		"entry": entry, "searched": searched, "guard_file": t.guard, "guard_file_state": localState, "include_line": include, "system_guard_file": sys.guard, "system_guard_state": systemState, "hosts_file": t.hosts, "hosts": hosts, "downgrade_in_effect": guarded, "entry_home_only": strings.HasPrefix(entry, t.directory+"/")}
	for k, v := range status {
		result[k] = v
	}
	result["conclusion"] = "TERM=" + term + " (" + why + ")"
	if auto == termFallback {
		result["fix"] = "saurus terminfo setup"
	}
	return result, nil
}
