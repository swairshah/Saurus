package main

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestResumeRejectionVsIgnore(t *testing.T) {
	token := newToken()
	now := time.Now().Unix()
	sign := func(fields string, stamp int64) string {
		raw := fmt.Sprintf("pid=123:time=%d:%s", stamp, fields)
		return fmt.Sprintf("%s:mac=%x", raw, sha256.Sum256([]byte(raw+":"+token)))
	}
	original := &Resume{PID: 123, Time: now, Argv: []string{"editor"}}
	b := &Block{token: token, resume: original}
	for _, payload := range []string{sign("clear=1", now) + "a", sign("clear=1", now-80), sign("clear=1", now-1), sign("clear=1", now+80), sign("argv=???", now-1)} {
		if b.report(payload) != "" || b.resume != original {
			t.Fatal("unauthenticated or stale report affected current owner")
		}
	}
	for _, payload := range []string{"clear=1", "clear=1:argv=YQ==", "argv=YQ==:argv=Yg==", "argv=YQ==:need=unknown", "argv=AA==", "argv=Ag", "argv=LmkvZg==", "argv=YQ==:cwd=YQ==", "argv=YQ==" + strings.Repeat(",Yg==", 128)} {
		b.resume = original
		want := "rejected"
		if payload == "clear=1" {
			want = "clear"
		}
		if b.report(sign(payload, now)) != want || b.resume != nil {
			t.Errorf("old record survived replacement %q", payload)
		}
	}
}

func TestResumeFlagsAndExclusions(t *testing.T) {
	id := "f01fab12-1900-502d-8310-8589af4d759f"
	rule := defaultResumeRule("claude")
	report := []string{"claude", "--resume", id}
	for _, tt := range []struct {
		started, flags []string
		refuse         bool
	}{
		{[]string{"--model=alpha", "--continue", "prompt", "--verbose", "--", "--unknown"}, []string{"--model=alpha", "--verbose"}, false},
		{[]string{"--model", "-z", "--tools", "a", "b", "--debug", "--brief", "--file", "1", "2"}, []string{"--model", "-z", "--tools", "a", "b", "--debug", "--brief"}, false},
		{[]string{"--model", "mcp", "--debug", "trace"}, []string{"--model", "mcp", "--debug", "trace"}, false},
		{[]string{"--verbose", "mcp"}, nil, true},
		{[]string{"--not-registered"}, nil, true},
		{[]string{"--model"}, nil, true},
		{[]string{"--verbose=text"}, nil, true},
		{[]string{"--resume", id, "--model", "two words", "--continue"}, []string{"--model", "two words"}, false},
	} {
		out, why := reportCommand(rule, report, append([]string{"claude"}, tt.started...), "/")
		if tt.refuse != (why != "") || !tt.refuse && !slices.Equal(out, append(slices.Clone(report), tt.flags...)) {
			t.Errorf("%v: %v (%s)", tt.started, out, why)
		}
	}
	// A suffix supplied by the reporter does not create a flag absent at startup.
	got, err := reportCommand(rule, append(slices.Clone(report), "--verbose"), []string{"claude"}, "/")
	if err != "" || !slices.Equal(got, report) {
		t.Fatal(got, err)
	}
}

func TestResumeSettingsEdits(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "init.lua")
	body := `rex.set("resume.trust.codex.dir","~/old")
rex.set("resume.trust.codex",{command={"editor", {"-s","--session"},rex.match.id{prefix="item:"}},flags={["--theme"]={action="keep",values=1}},env={EDITOR_DIR="keep"}})
rex.set("resume.trust.codex.flags.--theme","drop")
rex.set("resume.trust.codex.dir",false)
rex.set("resume.trust.codex.env.EDITOR_DIR",false)
rex.set("resume.trust.codex.env.FOLDER","keep")
rex.set("resume.trust.ignored",{command={"cat",rex.match.any}})
rex.set("resume.trust.invalid",{command={"test"},flags={["-x"]={"keep",values=2}}})
rex.set("resume.defaults",false)`
	if err := os.WriteFile(file, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err := configReport(file)
	if err != nil {
		t.Fatal(err)
	}
	rules := cfg["resume_rules"].([]M)
	if len(rules) != 1 || len(cfg["diagnostics"].([]M)) != 2 || str(rules[0], "source") != "init.lua:2" {
		t.Fatal(cfg)
	}
	rule := obj(rules[0], "rule")
	action, count := resumeFlag(obj(rule, "flags")["--theme"])
	if action != "drop" || count != "one" || rule["dir"] != nil || obj(rule, "env")["EDITOR_DIR"] != nil || !allowedResumeEnv(rule, "FOLDER") {
		t.Fatal(rule)
	}
	report := []string{"editor", "-s", "item:foo_12"}
	got, reason := reportCommand(rule, report, []string{"editor", "--theme", "ice"}, "/")
	if reason != "" || !slices.Equal(got, report) {
		t.Fatal(got, reason)
	}
	if _, reason := reportCommand(rule, []string{"editor", "-s", "missing"}, report, "/"); reason == "" {
		t.Fatal("missing prefix accepted")
	}
}

func TestResumeDetectionBoundaries(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "notes.md")
	if err := os.WriteFile(file, []byte("hello"), 0600); err != nil {
		t.Fatal(err)
	}
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(dir, "outside")); err != nil {
		t.Fatal(err)
	}
	f := M{"1": "keep", "values": 1.0}
	rule := M{"command": []any{"viewer", M{"match": "under", "dir": dir}}, "detect": true, "flags": M{"-p": f, "-v": "keep", "--once": "drop"}}
	good := []string{"viewer", "-p", "23", "notes.md", "--once", "-v", "", ""}
	out, reason := detectCommand(rule, "viewer", good, dir)
	if reason != "" || !slices.Equal(out, []string{"viewer", "-p", "23", "notes.md", "-v"}) {
		t.Fatal(out, reason)
	}
	for _, args := range [][]string{{"viewer", dir}, {"viewer", "outside"}, {"viewer", "notes.md", "extra"}, {"viewer", "./nested/../notes.md"}, {"viewer", "-p23", file}, {"viewer", "-v"}, {"viewer", "--", file}} {
		if _, reason := detectCommand(rule, "viewer", args, dir); reason == "" {
			t.Errorf("accepted %v", args)
		}
	}
	rule["run"] = []any{"viewer", "index"}
	if out, reason := detectCommand(rule, "viewer", good, dir); reason != "" || !slices.Equal(out, []string{"viewer", "index"}) {
		t.Fatal(out, reason)
	}
}

func TestResumeRestoreUsesCurrentRule(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "reader")
	if err := os.WriteFile(path, []byte("test"), 0700); err != nil {
		t.Fatal(err)
	}
	rule := M{"command": []any{"reader", M{"match": "name"}}, "dir": dir, "detect": true, "env": M{"LAB_COLOR": "keep"}, "flags": M{"-v": "keep"}}
	book := resumeBook{active: []M{{"rule": rule, "name": "demo"}}}
	saved := &savedProgram{Rule: "demo", Cwd: dir, Command: []string{"reader", "-v", "notes"}, ProgramPath: path, Detected: true, Env: []string{"LAB_COLOR=red"}}
	if !saved.authorized(&book) {
		t.Fatal("expected exact match")
	}
	for field, replacement := range (M{"env": M{"LAB_COLOR": "drop"}, "dir": t.TempDir(), "detect": false, "flags": M{"-v": "drop"}, "run": []any{"reader", "new"}}) {
		old := rule[field]
		rule[field] = replacement
		if saved.authorized(&book) {
			t.Errorf("allowed stale %s", field)
		}
		rule[field] = old
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if saved.authorized(&book) {
		t.Fatal("resumed missing executable")
	}
	if resolveProgram("reader", ".:bin:../other") != "" {
		t.Fatal("searched relative path")
	}
}

func TestResumeScopedEnvironment(t *testing.T) {
	env := resumeEnvironment([]byte("FOO=abc=def\x00SKIP=xyz\x00PATH=/test\x00"), map[string]bool{"PATH": true, "FOO": true})
	if len(env) != 2 || env["FOO"] != "abc=def" || env["PATH"] != "/test" {
		t.Fatal(env)
	}
	for _, reserved := range []string{"OSC7577_TOKEN", "SSH_AUTH_SOCK", "SAURUS_BLOCK", "REX_CONFIG", "GHOSTTY_SHELL_FEATURES"} {
		if allowedResumeEnv(M{"env": M{reserved: "keep"}}, reserved) {
			t.Fatal(reserved)
		}
	}
}

func TestResumeEventPublishesOnlyPublicFields(t *testing.T) {
	view := M{
		"owner": M{"pid": 42, "name": "writer", "argv": "sensitive"},
		"cwd":   "/tmp", "program": "writer", "reported_at": "now", "chosen": true, "trusted": true, "rule": "writer",
		"command": []string{"writer", "sensitive"}, "reported_command": []string{"writer", "sensitive"},
		"env": []string{"LAB_COLOR=sensitive"}, "program_path": "/sensitive", "future": "sensitive",
	}
	event := resumeChange("report", view)
	rows, _ := event["records"].([]M)
	if len(rows) != 1 || str(event, "reason") != "report" {
		t.Fatal("resume event must contain one report")
	}
	if strings.Contains(string(encoded(event)), "sensitive") {
		t.Fatal("resume broadcast leaked a command, environment or internal field")
	}
	if len(rows[0]) != 7 || len(obj(rows[0], "owner")) != 2 || view["command"] == nil || obj(view, "owner")["argv"] == nil {
		t.Fatal("lost public fields or mutated private view")
	}
	for _, reason := range []string{"owner_exited", "clear", "rejected"} {
		data := resumeChange(reason, nil)
		if str(data, "reason") != reason || string(encoded(data["records"])) != "[]" {
			t.Fatalf("invalid removal: %v", data)
		}
	}
}

func TestResumeRelativeLaunchUsesRunningExecutable(t *testing.T) {
	dir := t.TempDir()
	tool := filepath.Join(dir, "viewer")
	other := filepath.Join(dir, "other")
	for _, path := range []string{tool, other} {
		if err := os.WriteFile(path, []byte("fixture"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	rule := M{"command": []any{"viewer", M{"match": "name"}}, "dir": dir, "detect": true}
	book := resumeBook{active: []M{{"rule": rule, "name": "read"}}}
	live := liveCommand{pid: 8, owner: M{"path": tool}, argv: []string{"./viewer", "notes"}, env: map[string]string{"PATH": dir}, cwd: dir}
	_, saved := live.choose(&book)
	if saved == nil || !slices.Equal(saved.Command, []string{"viewer", "notes"}) || saved.ProgramPath != tool || live.argv[0] != "./viewer" {
		t.Fatalf("failed to resolve relative launch: %+v", saved)
	}
	live.owner["path"] = other
	if _, bad := live.choose(&book); bad != nil {
		t.Fatal("accepted argv naming a different program")
	}
	live.owner["path"] = tool
	live.env["PATH"] = "."
	if _, bad := live.choose(&book); bad != nil {
		t.Fatal("trusted a relative PATH entry")
	}
	if resumeArgvOK([]string{"./viewer", "notes"}) {
		t.Fatal("allowed a relative stored executable")
	}
}

func TestLocalProgramRestorePreview(t *testing.T) {
	f := setup(t)
	f.d.Lock()
	defer f.d.Unlock()
	ready := &Block{ID: "claude", Creator: terminal, resumeView: M{"program": "claude", "command": "secret"},
		restart: &savedProgram{Command: []string{"claude", "--resume", "secret"}}}
	denied := &Block{ID: "pi", Creator: terminal, resumeView: M{"program": "pi", "untrusted_reason": "no_rule", "env": "secret"}}
	pending := &Block{ID: "codex", Creator: terminal, StatusApp: "codex", Message: "secret"}
	f.d.Sessions = []*Session{{ID: "work", Detached: []*Block{
		ready, denied, pending, {Creator: terminal, StatusApp: "codex", Exited: true}, {Creator: terminal},
	}}}
	defer func() { f.d.Sessions = nil }()
	local := &Peer{local: M{"uid": os.Getuid()}}
	for _, test := range []struct {
		peer   *Peer
		method string
	}{
		{local, "server.status"},
		{&Peer{local: M{}, origin: "https://app.example"}, "saurus.status"},
		{&Peer{remote: &transportPeer{}}, "saurus.status"},
	} {
		result, err := f.d.request(test.peer, test.method, M{})
		if err != nil || result.(M)["program_restore"] != nil {
			t.Fatal("restore preview outside the local desktop status", err)
		}
	}
	result, err := f.d.request(local, "saurus.status", M{})
	if err != nil {
		t.Fatal(err)
	}
	preview := obj(result.(M), "program_restore")
	rows := preview["records"].([]M)
	if len(rows) != 3 || strings.Contains(string(encoded(preview)), "secret") {
		t.Fatal(rows)
	}
	if os.Geteuid() != 0 && (!flag(rows[0], "ready", false) || rows[1]["reason"] != "no_rule" || rows[2]["reason"] != "no_report") {
		t.Fatal(rows)
	}
	f.d.opts.noRestore = true
	disabled := f.d.restorePreview()
	if flag(disabled, "enabled", true) || disabled["records"].([]M)[0]["reason"] != "disabled" {
		t.Fatal(disabled)
	}
}
