package main

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode/utf8"
)

// Only the resulting command is eligible for a snapshot. Do not retain
// original prompts, ignored flags, the report token or the process environment.
type savedProgram struct {
	Rule        string   `json:"rule"`
	Cwd         string   `json:"cwd"`
	ProgramPath string   `json:"program_path"`
	Command     []string `json:"command"`
	Env         []string `json:"env,omitempty"`
	Detected    bool     `json:"detected,omitempty"`
	Review      string   `json:"review,omitempty"`
	FixedRule   string   `json:"fixed_rule,omitempty"`
}

func resumeEnvironment(raw []byte, keep map[string]bool) map[string]string {
	out := map[string]string{}
	for len(raw) > 0 {
		var entry []byte
		entry, raw, _ = bytes.Cut(raw, []byte{0})
		name, data, ok := bytes.Cut(entry, []byte{'='})
		if !ok || !keep[string(name)] || len(data) > 16384 || !utf8.Valid(data) {
			continue
		}
		out[string(name)] = string(data)
	}
	return out
}

func reservedResumeEnv(key string) bool {
	return key == "OSC7577_TOKEN" || key == "SSH_AUTH_SOCK" || strings.HasPrefix(key, "SAURUS_") || strings.HasPrefix(key, "REX_") || strings.HasPrefix(key, "GHOSTTY_")
}

func allowedResumeEnv(rule M, key string) bool {
	return !reservedResumeEnv(key) && obj(rule, "env")[key] == "keep"
}

func resumeShell(sh string) bool {
	switch filepath.Base(sh) {
	case "sh", "bash", "zsh", "dash", "ash", "ksh", "mksh", "oksh", "pdksh", "yash", "fish", "nu":
		return true
	}
	return false
}

// Walk only the current terminal's foreground lineage. Starting a program
// outside a non-shell parent could omit its wrapper or containment.
func (b *Block) foregroundOwner(pid int) M {
	if pid <= 1 || b.PID <= 1 {
		return nil
	}
	parent, owner := processDetails(pid)
	if owner == nil || owner["user_id"] != os.Geteuid() {
		return nil
	}
	for i := 0; pid != b.PID; i++ {
		if i >= 12 || parent <= 1 {
			return nil
		}
		pid = parent
		var info M
		parent, info = processDetails(pid)
		if info == nil || info["user_id"] != os.Geteuid() {
			return nil
		}
		path := str(info, "path")
		if path == "" || !resumeShell(path) && path != str(owner, "path") {
			return nil
		}
	}
	return owner
}

func sameProgram(path, actual string) bool {
	if path == "" || actual == "" {
		return false
	}
	a, e := os.Stat(path)
	if e != nil {
		return false
	}
	b, e := os.Stat(actual)
	return e == nil && os.SameFile(a, b)
}

// Recognize an interpreter's explicit script argument. An option, inline
// command, module name or arbitrary argument is never a program identity.
func scriptProgram(path string, argv []string, cwd string) string {
	if len(argv) < 2 || !executableName(filepath.Base(argv[1])) || strings.HasPrefix(argv[1], "-") {
		return ""
	}
	switch filepath.Base(path) {
	case "node", "nodejs", "python", "python3", "ruby", "bun", "deno", "perl", "bash", "sh", "zsh":
	default:
		return ""
	}
	candidate := argv[1]
	if !filepath.IsAbs(candidate) {
		candidate = filepath.Join(cwd, candidate)
	}
	if checkedFile(candidate) {
		return candidate
	}
	return ""
}

type liveCommand struct {
	pid    int
	owner  M
	argv   []string
	cwd    string
	env    map[string]string
	report *Resume
	review string
}

func (b *Block) liveProgram(book *resumeBook) *liveCommand {
	if b.Exited || b.closed || b.pty == nil || b.held {
		return nil
	}
	pid := b.foreground()
	if b.resume != nil && pid != b.resume.PID {
		b.resume = nil
	}
	if b.resume == nil && !book.detect {
		return nil
	}
	child := 0
	if b.resume != nil {
		child = b.resume.reviewChild
	}
	live := b.inspectForeground(pid, book, child)
	if live != nil && b.resume != nil {
		live.cwd, live.report = b.resume.Cwd, b.resume
	}
	return live
}

func (b *Block) inspectForeground(pid int, book *resumeBook, child int) *liveCommand {
	owner := b.foregroundOwner(pid)
	if owner == nil {
		return nil
	}
	keep := map[string]bool{"PATH": true}
	if b.resume != nil && len(b.resume.Argv) > 0 && b.resume.Argv[0] == "pi" {
		keep["PI_MANAGED_INSTALL_ROOT"] = true
	}
	for _, entry := range book.active {
		rule := obj(entry, "rule")
		for key := range obj(rule, "env") {
			if allowedResumeEnv(rule, key) {
				keep[key] = true
			}
		}
	}
	args, env := resumeProcessArgs(pid, keep)
	if len(args) == 0 || len(args) > 512 || b.foreground() != pid {
		return nil
	}
	cwd := first(str(owner, "cwd"), b.Cwd)
	if sameProgram(cwd, b.Cwd) {
		cwd = b.Cwd
	}
	if !filepath.IsAbs(cwd) {
		return nil
	}
	live := &liveCommand{pid: pid, owner: owner, argv: args, cwd: cwd, env: env}
	if child != 0 {
		return live.reviewAgent(child, keep)
	}
	return live
}

func (live *liveCommand) choose(book *resumeBook) (M, *savedProgram) {
	executable := str(live.owner, "path")
	started := live.argv
	// A shell can supply ./bin/tool as argv[0]. Resolve that spelling only
	// for inspecting this running process, and only if it is the OS-reported
	// executable. Saved commands and reported paths keep their own checks.
	if arg := started[0]; !filepath.IsAbs(arg) && strings.Contains(arg, "/") &&
		validResumeText(arg) && !strings.HasPrefix(arg, "-") {
		path := filepath.Join(live.cwd, arg)
		if sameProgram(path, executable) {
			started = slices.Clone(started)
			started[0] = path
		}
	}
	detected := live.report == nil
	target := started[0]
	timestamp := time.Now().UTC().Truncate(time.Second)
	if !detected {
		target = live.report.Argv[0]
		timestamp = time.Unix(live.report.Time, 0).UTC()
	} else if !executableName(target) {
		return nil, nil
	}
	ownerName := first(str(live.owner, "name"), filepath.Base(executable))
	if live.review != "" {
		ownerName = "rexstack"
	}
	view := M{"owner": M{"pid": live.pid, "name": ownerName}, "program": filepath.Base(target), "cwd": live.cwd, "reported_at": timestamp}
	if detected {
		view["source"] = "detected"
		view["command"] = []string{filepath.Base(target)}
	} else {
		view["chosen"] = true
		view["command"] = live.report.Argv
	}
	reason := "no_rule"
	// An explicitly configured absolute program outranks a bare name.
	for _, absolute := range []bool{true, false} {
		for _, entry := range book.active {
			rule := obj(entry, "rule")
			if detected && !flag(rule, "detect", false) {
				continue
			}
			for _, program := range resumeWords(list(rule, "command")[0]) {
				if filepath.IsAbs(program) != absolute {
					continue
				}
				if absolute {
					if program != target && (!detected || program != executable) {
						continue
					}
				} else if filepath.Base(target) != program {
					continue
				}
				if !ruleDirectory(rule, live.cwd) {
					reason = "dir_not_allowed"
					continue
				}
				path := program
				if !detected && filepath.IsAbs(target) {
					path = target
				}
				path = resolveProgram(path, live.env["PATH"])
				argv := started
				if !sameProgram(path, executable) {
					if script := scriptProgram(executable, started, live.cwd); !detected && sameProgram(path, script) {
						argv = started[1:]
					} else if !detected && target == "pi" {
						path, reason = live.managedPiLauncher(path)
						if reason != "" {
							continue
						}
					} else if !detected || rule["run"] == nil {
						reason = "program_mismatch"
						continue
					}
				}
				if !resumeArgvOK(argv) {
					reason = "invalid_argv"
					continue
				}
				var command []string
				if detected {
					command, reason = detectCommand(rule, program, argv, live.cwd)
				} else {
					command, reason = reportCommand(rule, live.report.Argv, argv, live.cwd)
				}
				if reason != "" {
					continue
				}
				fixed := ""
				if detected && rule["run"] != nil {
					path = resolveProgram(command[0], live.env["PATH"])
					fixed = fmt.Sprintf("%x", sha256.Sum256(encoded(rule)))
				}
				if path == "" || !resumeArgvOK(command) {
					reason = "program_not_found"
					continue
				}
				saved := &savedProgram{Rule: str(entry, "name"), Command: command, Cwd: live.cwd, ProgramPath: path, Detected: detected, FixedRule: fixed, Review: live.review}
				if saved.Review != "" && !saved.validReview() {
					reason = "command_mismatch"
					continue
				}
				for _, key := range slices.Sorted(maps.Keys(obj(rule, "env"))) {
					if v, found := live.env[key]; found && allowedResumeEnv(rule, key) {
						saved.Env = append(saved.Env, key+"="+v)
					}
				}
				if len(saved.Env) > 0 {
					view["env"] = saved.Env
				}
				if !detected && !slices.Equal(command, live.report.Argv) {
					view["reported_command"] = live.report.Argv
				}
				view["command"] = command
				if !filepath.IsAbs(command[0]) {
					view["program_path"] = path
				}
				view["rule"] = saved.Rule
				view["trusted"], view["chosen"] = true, true
				return view, saved
			}
		}
	}
	if detected && reason == "no_rule" {
		return nil, nil
	}
	view["untrusted_reason"] = reason
	return view, nil
}

func (d *Server) refreshProgram(b *Block) {
	old := b.resumeView
	b.restart, b.resumeView = nil, nil
	if d.config == nil || b.Creator != terminal || d.opts.noRestore || os.Geteuid() == 0 {
		return
	}
	live := b.liveProgram(&d.config.resume)
	if live == nil {
		return
	}
	view, saved := live.choose(&d.config.resume)
	if view == nil {
		return
	}
	if live.report == nil && obj(old, "owner")["pid"] == live.pid && str(old, "source") == "detected" {
		view["reported_at"] = old["reported_at"]
	}
	b.resumeView = view
	if d.configError == "" {
		b.restart = saved
	}
}

// Broadcast only the public description. Commands, report arguments, program
// paths and retained environment values belong to program_resume_records.
func resumeChange(reason string, view M) M {
	records := []M{}
	if view != nil {
		record := fields(view, "program cwd reported_at source chosen trusted rule untrusted_reason")
		record["owner"] = fields(obj(view, "owner"), "pid name")
		records = append(records, record)
	}
	return M{"records": records, "reason": reason}
}

func (d *Server) checkProgram(b *Block, rulesChanged bool) {
	old := b.resumeView
	d.refreshProgram(b)
	if b.held || bytes.Equal(encoded(old), encoded(b.resumeView)) {
		return
	}
	view := b.resumeView
	reason := "detected"
	switch {
	case rulesChanged:
		reason = "rules_changed"
		// Rex sends the last detected identity once when a rule is
		// withdrawn. It no longer appears in the resumable records.
		if view == nil && str(old, "source") == "detected" && obj(old, "owner")["pid"] == b.foreground() {
			view = fields(old, "owner program cwd reported_at source")
			view["untrusted_reason"] = "no_rule"
		}
	case view == nil:
		reason = "owner_exited"
	case str(view, "source") != "detected":
		reason = "report"
	}
	d.terminalEvents(b)("program_resume_changed", resumeChange(reason, view))
}
func (d *Server) scanPrograms(rulesChanged bool) {
	if d.opts.noRestore || os.Geteuid() == 0 {
		return
	}
	for _, b := range d.blocks {
		if b.Creator == terminal && (b.resume != nil || b.resumeView != nil || d.config != nil && d.config.resume.detect) {
			d.checkProgram(b, rulesChanged)
		}
	}
}
