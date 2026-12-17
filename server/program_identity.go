package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// Only the process name and the interpreter's script help the desktop pick
// artwork. Do not send arbitrary command arguments or persist this hint.
type foregroundIdentity struct {
	PID        int    `json:"pid"`
	Name       string `json:"name"`
	Script     string `json:"script,omitempty"`
	Executable string `json:"executable,omitempty"`
}

func programIdentity(process M) foregroundIdentity {
	info := obj(process, "foreground")
	if len(info) == 0 {
		info = obj(process, "child")
	}
	path := first(str(info, "invoked_path"), str(info, "path"))
	if strings.Contains(path, "/claude/versions/") {
		path = "claude"
	} else if path != "" {
		path = filepath.Base(path)
	}
	pid, ok := info["pid"].(int)
	if !ok {
		pid = int(num(info, "pid", 0))
	}
	return foregroundIdentity{PID: pid, Name: str(info, "name"), Script: str(info, "script"), Executable: path}
}

// Read a short prefix for interpreter flags without retaining the command
// line or reading the process environment for display.
const displayArgLimit = 8

var displayRuntime = regexp.MustCompile(`^(python|nodejs|node|bun|ruby|php)([0-9]+(\.[0-9]+)*)?$`)

// Interpreters can run ordinary non-executable source files. This hint is
// display-only. Resume rules independently require an executable program.
func displayScript(path string, argv []string, cwd string) string {
	runtime := displayRuntime.FindStringSubmatch(filepath.Base(path))
	if len(runtime) == 0 {
		return scriptProgram(path, argv, cwd)
	}
	if len(argv) < 2 {
		return ""
	}
	args := argv[1:]
	for len(args) > 0 {
		arg := args[0]
		if arg == "--" || (runtime[1] == "bun" && arg == "run") || (runtime[1] == "php" && arg == "-f") {
			args = args[1:]
			break
		}
		if !strings.HasPrefix(arg, "-") {
			break
		}
		// Skip known switches without values. Never treat inline code,
		// module names, option values or trailing arguments as a script.
		if runtime[1] != "python" || len(arg) < 2 || strings.Trim(arg[1:], "bBdEhiIOPqRsSuvVx") != "" {
			return ""
		}
		args = args[1:]
	}
	if len(args) == 0 || !validResumeText(args[0]) || !executableName(filepath.Base(args[0])) {
		return ""
	}
	script := args[0]
	if !filepath.IsAbs(script) {
		if !filepath.IsAbs(cwd) {
			return ""
		}
		script = filepath.Join(cwd, script)
	}
	if info, err := os.Stat(script); err == nil && info.Mode().IsRegular() {
		return script
	}
	return ""
}

// Resolve the name of a symlink such as ~/.local/bin/claude as well as
// the binary it currently targets. Ignore flags, inline code and prompts.
func describeInvocation(info M, pid int) {
	if info["user_id"] != os.Geteuid() {
		return
	}
	path := first(str(info, "path"), str(info, "name"))
	argv, _ := resumeProcessArgs(pid, nil)
	if len(argv) == 0 {
		return
	}
	if filepath.IsAbs(argv[0]) && argv[0] != path && sameProgram(argv[0], path) {
		info["invoked_path"] = argv[0]
	}
	if script := displayScript(path, argv, str(info, "cwd")); script != "" {
		info["script"] = script
	}
}

// Pre-notification local daemons report the executable but omit interpreter
// and symlink details. Enrich only the desktop's process replies for a process
// owned by this account with a matching executable. Never send this upstream.
func legacyIconReply(buf []byte) []byte {
	if !bytes.Contains(buf, []byte("icon-probe:")) {
		return buf
	}
	var reply M
	if json.Unmarshal(buf, &reply) != nil || str(reply, "type") != "response" || !strings.HasPrefix(str(reply, "id"), "icon-probe:") {
		return buf
	}
	fg := obj(obj(reply, "payload"), "foreground")
	pid := int(num(fg, "pid", 0))
	if pid <= 1 || str(fg, "path") == "" || str(fg, "script") != "" {
		return buf
	}
	_, info := processDetails(pid)
	if str(info, "path") != str(fg, "path") || str(info, "name") != str(fg, "name") {
		return buf
	}
	describeInvocation(info, pid)
	for _, key := range []string{"invoked_path", "script"} {
		if s := str(info, key); s != "" {
			fg[key] = s
		}
	}
	return encoded(reply)
}

// An agent may exit without sending an OSC 7501 clear. Keep records from
// the active process and its parents while a nested program is running.
func (b *Block) expireProgramStatus(pid int, ancestors []M) []string {
	var removed []string
	for key, record := range b.records {
		owner, ok := obj(record, "owner")["pid"].(int)
		if !ok || owner == pid || owner == b.PID {
			continue
		}
		parent := false
		for _, info := range ancestors {
			if info["pid"] == owner {
				parent = true
				break
			}
		}
		if !parent {
			delete(b.records, key)
			removed = append(removed, key)
		}
	}
	if len(removed) > 0 {
		b.summarize()
	}
	return removed
}

// Polling TIOCGPGRP also detects silent programs. Only inspect the full
// process chain on a transition or occasionally to catch exec in place.
func (d *Server) scanForeground(now time.Time) {
	d.Lock()
	defer d.Unlock()
	d.expireClients(now)
	d.expireDisplays(now)
	observed := len(d.peers) > 0 || d.config != nil && flag(d.config.meta, "process_events", false)
	for _, b := range d.blocks {
		// A status can outlive the client that launched its program. Expire it
		// even if the next client only connects for a single status query.
		if !observed && len(b.records) == 0 {
			continue
		}
		if b.Creator != terminal || b.pty == nil || b.closed || b.held || b.Exited || b.Placement == "detached" {
			continue
		}
		pid := b.foreground()
		if pid <= 1 || b.Foreground != nil && pid == b.Foreground.PID && now.Before(b.nextProcessCheck) {
			continue
		}
		b.nextProcessCheck = now.Add(2 * time.Second)
		process := b.process()
		if len(obj(process, "foreground")) == 0 || b.foreground() != pid {
			continue
		}
		next := programIdentity(process)
		if next.PID != pid {
			continue
		}
		ancestors, _ := process["ancestors"].([]M)
		if ids := b.expireProgramStatus(pid, ancestors); len(ids) > 0 {
			d.event("terminal.program_status_removed", M{"session_id": b.Session, "block_id": b.ID, "creator_name": terminal, "ids": ids, "reason": "exit"})
		}
		if b.Foreground != nil && *b.Foreground == next {
			continue
		}
		b.Foreground = &next
		b.ports.next, b.ports.interval = time.Time{}, 0
		b.processGeneration++
		event := fields(process, "foreground ancestors")
		event["session_id"], event["block_id"], event["creator_name"] = b.Session, b.ID, terminal
		event["generation"] = b.processGeneration
		d.event("terminal.process_changed", event)
	}
}
