package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"golang.org/x/sys/unix"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// A report is just a request. Only a rule-matched command from the foreground
// program can be retained for restart. The token is private to this PTY.
type Resume struct {
	PID   int      `json:"pid"`
	Time  int64    `json:"time"`
	Argv  []string `json:"argv"`
	Cwd   string   `json:"cwd"`
	Clear bool     `json:"clear,omitempty"`
}

var resumeKey = regexp.MustCompile(`^[a-z]{1,32}$`)
var number = regexp.MustCompile(`^[1-9][0-9]*$`)
var identifiers = map[string]*regexp.Regexp{
	"uuid": regexp.MustCompile(`^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$`),
	"id":   regexp.MustCompile(`^[a-zA-Z0-9_]{1,128}$`),
	"name": regexp.MustCompile(`^[a-zA-Z0-9_][a-zA-Z0-9_.@:/-]{0,254}$`),
}

func newToken() string {
	data := make([]byte, 32)
	rand.Read(data)
	return base64.RawURLEncoding.EncodeToString(data)
}
func decodedText(v string) (string, bool) {
	enc := base64.RawStdEncoding.Strict()
	if strings.Contains(v, "=") {
		enc = base64.StdEncoding.Strict()
	}
	data, e := enc.DecodeString(v)
	return string(data), e == nil && utf8.Valid(data) && strings.IndexFunc(string(data), unicode.IsControl) < 0
}
func parseReport(body, token string, now int64) *Resume {
	if len(body) > 8192 || len(token) < 22 {
		return nil
	}
	raw, mac, ok := strings.Cut(body, ":mac=")
	if !ok || len(mac) != 64 {
		return nil
	}
	digest := sha256.Sum256([]byte(raw + ":" + token))
	if subtle.ConstantTimeCompare([]byte(hex.EncodeToString(digest[:])), []byte(mac)) != 1 {
		return nil
	}
	fields := map[string]string{}
	for _, pair := range strings.Split(raw, ":") {
		k, v, ok := strings.Cut(pair, "=")
		if !ok || !resumeKey.MatchString(k) || !statusValue.MatchString(v) || k == "mac" {
			return nil
		}
		if _, dup := fields[k]; dup {
			return nil
		}
		fields[k] = v
	}
	if !number.MatchString(fields["time"]) || !number.MatchString(fields["pid"]) {
		return nil
	}
	stamp, e := strconv.ParseInt(fields["time"], 10, 64)
	if e != nil || stamp < now-60 || stamp > now+60 {
		return nil
	}
	pid, e := strconv.ParseInt(fields["pid"], 10, 32)
	if e != nil {
		return nil
	}
	if need, ok := fields["need"]; ok {
		for _, key := range strings.Split(need, ",") {
			switch key {
			case "pid", "time", "argv", "cwd", "mac", "need", "clear":
			default:
				return nil
			}
		}
	}
	rec := &Resume{PID: int(pid), Time: stamp}
	if v, ok := fields["cwd"]; ok {
		dir, valid := decodedText(v)
		if !valid || !filepath.IsAbs(dir) {
			return nil
		}
		rec.Cwd = dir
	}
	if v, ok := fields["clear"]; ok {
		if _, both := fields["argv"]; v != "1" || both {
			return nil
		}
		rec.Clear = true
		return rec
	}
	for _, item := range strings.Split(fields["argv"], ",") {
		val, ok := decodedText(item)
		if !ok || len(rec.Argv) >= 128 {
			return nil
		}
		rec.Argv = append(rec.Argv, val)
	}
	exe := rec.Argv[0]
	if exe == "" || strings.HasPrefix(exe, "-") || strings.Contains(exe, "/") && !filepath.IsAbs(exe) {
		return nil
	}
	return rec
}
func under(root, cwd string) bool {
	root = expand(root)
	if !filepath.IsAbs(root) || !filepath.IsAbs(cwd) {
		return false
	}
	a, e := filepath.EvalSymlinks(root)
	if e != nil {
		return false
	}
	b, e := filepath.EvalSymlinks(cwd)
	if e != nil {
		return false
	}
	rel, e := filepath.Rel(a, b)
	return e == nil && rel != ".." && !strings.HasPrefix(rel, "../")
}
func allowed(r *Resume, settings M) bool {
	if len(r.Argv) == 0 || r.Clear {
		return false
	}
	program := filepath.Base(r.Argv[0])
	key := "resume.trust." + program
	if disabled, ok := settings[key].(bool); ok && !disabled {
		return false
	}
	rule := obj(settings, key)
	command := list(rule, "command")
	if len(command) == 0 && flag(settings, "resume.defaults", true) {
		flagName := map[string]string{"pi": "--session", "codex": "resume", "opencode": "--session", "claude": "--resume", "copilot": "--resume", "gemini": "--resume", "crush": "--session"}[program]
		if flagName == "" {
			return false
		}
		matcher := "uuid"
		if program == "opencode" {
			matcher = "id"
		}
		command = []any{program, flagName, M{"match": matcher}}
	}
	if len(command) == 0 || len(command) != len(r.Argv) {
		return false
	}
	dirs := rule["dir"]
	if v, ok := settings[key+".dir"]; ok {
		dirs = v
	}
	if dirs != nil {
		roots, ok := dirs.([]any)
		if !ok {
			roots = []any{dirs}
		}
		found := false
		for _, v := range roots {
			root, _ := v.(string)
			if under(root, r.Cwd) {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	for i, spec := range command {
		arg := r.Argv[i]
		switch spec := spec.(type) {
		case string:
			if spec != arg {
				return false
			}
		case M:
			if i == 0 {
				return false
			}
			name := str(spec, "match")
			prefix := str(obj(spec, "options"), "prefix")
			if name == "under" {
				if !under(str(spec, "options"), arg) {
					return false
				}
				continue
			}
			re := identifiers[name]
			if re == nil || !strings.HasPrefix(arg, prefix) || !re.MatchString(strings.TrimPrefix(arg, prefix)) || strings.Contains(arg, "/.") {
				return false
			}
		default:
			return false
		}
	}
	return true
}
func (b *Block) foreground() int {
	if b.pty == nil || b.Exited {
		return 0
	}
	group, e := unix.IoctlGetInt(int(b.pty.Fd()), unix.TIOCGPGRP)
	if e != nil {
		return 0
	}
	return group
}
func processName(pid int) (int, string) {
	if pid < 1 {
		return 0, ""
	}
	out, e := exec.Command("/bin/ps", "-p", strconv.Itoa(pid), "-o", "ppid=,comm=").Output()
	if e != nil {
		return 0, ""
	}
	fields := strings.Fields(string(out))
	if len(fields) < 2 {
		return 0, ""
	}
	parent, _ := strconv.Atoi(fields[0])
	return parent, filepath.Base(strings.Join(fields[1:], " "))
}
func (b *Block) report(body string, settings M) bool {
	rec := parseReport(body, b.token, time.Now().Unix())
	if rec == nil {
		return false
	}
	if b.resume != nil && rec.PID == b.resume.PID && rec.Time < b.resume.Time {
		return false
	}
	if rec.Clear {
		if b.resume != nil && rec.PID == b.resume.PID {
			b.resume = nil
			return true
		}
		return false
	}
	if rec.Cwd == "" {
		rec.Cwd = b.Cwd
	}
	if !allowed(rec, settings) || rec.PID != b.foreground() {
		return false
	}
	parent, exe := processName(rec.PID)
	if rec.PID != b.PID && parent != b.PID || exe != filepath.Base(rec.Argv[0]) {
		return false
	}
	b.resume = rec
	return true
}
func restoreOptions(r *Resume, settings M) M {
	if r == nil || !allowed(r, settings) {
		return M{}
	}
	args := []any{}
	for _, arg := range r.Argv {
		args = append(args, arg)
	}
	return M{"command": args, "cwd": r.Cwd, "shell": "none"}
}
func (b *Block) resumeRecords() M {
	records := []M{}
	if r := b.resume; r != nil {
		records = append(records, M{"pid": r.PID, "argv": r.Argv, "cwd": r.Cwd, "chosen": true, "trusted": true})
	}
	return M{"records": records}
}
