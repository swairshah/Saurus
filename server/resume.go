package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/sys/unix"
)

// A report is just a request. Only a rule-matched command from the foreground
// program can be retained for restart. The token is private to this PTY.
type Resume struct {
	PID         int      `json:"pid"`
	Time        int64    `json:"time"`
	Argv        []string `json:"argv"`
	Cwd         string   `json:"cwd"`
	Clear       bool     `json:"clear,omitempty"`
	hook        bool     // A native report takes precedence over a SessionStart fallback.
	reviewChild int      // Only set after verifying the installed rex-stack launcher.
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

// A failed authenticity or freshness check must leave an older record alone.
// A verified but malformed replacement invalidates the owner's last command.
func reportEnvelope(body, token string, now int64) (*Resume, map[string]string) {
	if len(body) > 8192 || len(token) < 22 {
		return nil, nil
	}
	raw, mac, ok := strings.Cut(body, ":mac=")
	if !ok || len(mac) != 64 {
		return nil, nil
	}
	digest := sha256.Sum256([]byte(raw + ":" + token))
	if subtle.ConstantTimeCompare([]byte(hex.EncodeToString(digest[:])), []byte(mac)) != 1 {
		return nil, nil
	}
	fields := map[string]string{}
	malformed := false
	for _, pair := range strings.Split(raw, ":") {
		k, v, ok := strings.Cut(pair, "=")
		if !ok || !resumeKey.MatchString(k) || !statusValue.MatchString(v) || k == "mac" {
			malformed = true
			continue
		}
		if _, dup := fields[k]; dup {
			if k == "pid" || k == "time" {
				return nil, nil
			}
			malformed = true
		}
		fields[k] = v
	}
	if !number.MatchString(fields["time"]) || !number.MatchString(fields["pid"]) {
		return nil, nil
	}
	stamp, e := strconv.ParseInt(fields["time"], 10, 64)
	if e != nil || stamp < now-60 || stamp > now+60 {
		return nil, nil
	}
	pid, e := strconv.ParseInt(fields["pid"], 10, 32)
	if e != nil {
		return nil, nil
	}
	owner := &Resume{PID: int(pid), Time: stamp}
	if malformed {
		return owner, nil
	}
	return owner, fields
}

func parseReport(body, token string, now int64) *Resume {
	rec, fields := reportEnvelope(body, token, now)
	return resumePayload(rec, fields)
}
func resumePayload(rec *Resume, fields map[string]string) *Resume {
	if rec == nil || fields == nil {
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
func (b *Block) report(body string) string {
	rec, fields := reportEnvelope(body, b.token, time.Now().Unix())
	if rec == nil || b.resume != nil && rec.PID == b.resume.PID && rec.Time < b.resume.Time {
		return ""
	}
	if resumePayload(rec, fields) == nil || rec.Clear {
		if b.resume == nil || b.resume.PID != rec.PID {
			return ""
		}
		b.resume = nil
		if rec.Clear {
			return "clear"
		}
		return "rejected"
	}
	if b.foreground() != rec.PID {
		return ""
	}
	if rec.Cwd == "" {
		rec.Cwd = b.Cwd
	}
	b.resume = rec
	return "report"
}

func (b *Block) resumeRecords() M {
	records := []M{}
	if b.resumeView != nil {
		records = append(records, b.resumeView)
	}
	return M{"records": records}
}
