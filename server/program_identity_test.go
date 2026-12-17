package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestForegroundIsLiveAndTransient(t *testing.T) {
	f := setup(t)
	id := f.create()
	now := time.Now()
	f.d.scanForeground(now)
	f.d.scanForeground(now.Add(4 * time.Second))
	f.d.Lock()
	b := f.d.blocks[id]
	idle := b.Foreground
	count := b.processGeneration
	snapshot := encoded(f.d.snapshot())
	f.d.Unlock()
	if idle == nil || idle.PID <= 1 || idle.Name != "cat" || count != 1 {
		t.Fatalf("silent foreground program: %#v (%d changes)", idle, count)
	}
	if !bytes.Contains(snapshot, []byte(`"live_programs":true`)) || !bytes.Contains(snapshot, []byte(`"foreground":{`)) {
		t.Fatal("desktop missed current foreground")
	}
	if err := f.d.save(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(stateDir(), "state.json"))
	if err != nil || bytes.Contains(data, []byte(`"foreground":`)) {
		t.Fatalf("ephemeral program persisted: %v", err)
	}
}

func TestForegroundNames(t *testing.T) {
	for _, p := range []M{
		{"pid": 42, "name": "2.1.347", "path": "/bin/claude/versions/2.1.347"},
		{"pid": float64(42), "name": "2.1.347", "path": "/bin/2.1.347", "invoked_path": "/tools/claude"},
	} {
		got := programIdentity(M{"foreground": p})
		if got.PID != 42 || got.Executable != "claude" {
			t.Fatalf("%#v", got)
		}
	}
	plain := []byte(`{"type":"response","id":"other","payload":{"title":"icon-probe:123"}}`)
	if !bytes.Equal(legacyIconReply(plain), plain) {
		t.Fatal("rewrote unrelated response")
	}
}

func TestDesktopStatusOwner(t *testing.T) {
	b := &Block{records: map[string]M{
		"build":  {"id": "build", "state": "working", "owner": M{"pid": 87}},
		"review": {"id": "review", "state": "blocked", "owner": M{"pid": 93}},
	}}
	b.summarize()
	if b.StatusPID != 93 {
		t.Fatalf("wrong reporting process: %v", b.StatusPID)
	}
	b.status("state=clear")
	if b.StatusPID != 0 {
		t.Fatal("retained status owner after clear")
	}
	info := paneInspection{process: &controlQuery{}, title: &controlQuery{},
		status: &controlQuery{result: M{"records": []any{M{"state": "working", "owner": M{"pid": float64(87)}}}}}}
	if got := info.details(); num(got, "status_pid", 0) != 87 {
		t.Fatalf("no reporting process in public snapshot: %v", got)
	}
}

func TestDesktopTaskRows(t *testing.T) {
	f := setup(t)
	id := f.create()
	f.d.Lock()
	b := f.d.blocks[id]
	b.status("state=working:app=claude:title=UmV2aWV3")
	b.status("id=tests:state=blocked:msg=YXBwcm92ZQ")
	updated := str(b.records["tests"], "updated_at")
	reported := b.StatusUpdatedAt
	rows, summary := b.StatusRows, b.State
	f.d.Unlock()
	if updated == "" || reported != updated {
		t.Fatal("missing timestamp for the blocked task", reported, updated)
	}
	if len(rows) != 2 || str(rows[0], "title") != "Review" || str(rows[1], "effective_app") != "claude" ||
		str(rows[1], "msg") != "approve" || summary != "blocked" {
		t.Fatal(rows, summary)
	}
	info := paneInspection{process: &controlQuery{}, title: &controlQuery{},
		status: &controlQuery{result: M{"records": []any{rows[1], rows[0]}}}}
	if got := info.details(); !bytes.Equal(encoded(got["status_rows"]), encoded(rows)) || got["state"] != summary {
		t.Fatal(got)
	}
	if err := f.d.save(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(stateDir(), "state.json"))
	if err != nil || bytes.Contains(data, []byte("status_rows")) || bytes.Contains(data, []byte("approve")) ||
		bytes.Contains(data, []byte("status_updated_at")) {
		t.Fatalf("task text persisted: %v", err)
	}
	f.d.Lock()
	defer f.d.Unlock()
	b.status("id=tests:state=clear")
	if b.StatusRows != nil || b.RecordCount != 1 {
		t.Fatal("stale task preview")
	}
	for _, name := range []string{"a", "b", "c", "d", "e", "f", "g", "h", "i"} {
		b.status("id=" + name + ":state=done")
	}
	if len(b.StatusRows) != 8 || b.RecordCount != 10 || bytes.Contains(encoded(b.StatusRows), []byte("owner")) {
		t.Fatal(b.StatusRows)
	}
}

func TestDesktopStatusTime(t *testing.T) {
	early := M{"id": "a", "state": "done", "title": "First", "updated_at": "2026-12-15T12:00:00Z"}
	late := M{"id": "b", "state": "done", "title": "Second", "updated_at": "2026-12-15T12:00:00.000003Z"}
	idle := M{"id": "c", "state": "idle", "updated_at": "2026-12-16T12:00:00Z"}
	b := &Block{records: map[string]M{"a": early, "b": late, "c": idle}}
	b.summarize()
	if b.StatusTitle != "Second" || b.StatusUpdatedAt != late["updated_at"] {
		t.Fatal("wrong native primary", b.StatusTitle, b.StatusUpdatedAt)
	}
	info := paneInspection{process: &controlQuery{}, title: &controlQuery{},
		status: &controlQuery{result: M{"records": []any{late, early, idle}}}}
	if got := info.details(); got["status_title"] != "Second" || got["status_updated_at"] != late["updated_at"] {
		t.Fatal("wrong public primary", got)
	}
	clear(b.records)
	b.summarize()
	if b.StatusUpdatedAt != "" {
		t.Fatal("stale activity timestamp")
	}
}

func TestStatusFollowsProcessLifetime(t *testing.T) {
	b := &Block{PID: 22, records: map[string]M{
		"agent":  {"owner": M{"pid": 45}, "app": "codex", "state": "working"},
		"editor": {"owner": M{"pid": 46}, "app": "nvim", "state": "idle"},
	}}
	b.summarize()
	if removed := b.expireProgramStatus(46, []M{{"pid": 45}}); len(removed) != 0 || b.StatusApp != "codex" {
		t.Fatal("lost active parent", removed)
	}
	if removed := b.expireProgramStatus(22, nil); len(removed) != 2 || b.StatusApp != "" || b.RecordCount != 0 {
		t.Fatal("agent still shown at prompt", removed)
	}
}

func TestExpireStatusWithoutDesktop(t *testing.T) {
	f := setup(t)
	id := f.create()
	f.d.Lock()
	delete(f.d.peers, f.p.ID)
	b := f.d.blocks[id]
	b.records["agent"] = M{"owner": M{"pid": -1}, "app": "pi", "state": "working"}
	b.summarize()
	f.d.Unlock()
	f.d.scanForeground(time.Now())
	f.d.Lock()
	defer f.d.Unlock()
	if b.StatusApp != "" || b.RecordCount != 0 {
		t.Fatal("stale report survived a disconnected client")
	}
}

func TestInterpreterDisplayIsNotAResumeCommand(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "workbench.py")
	if err := os.WriteFile(file, []byte("input()"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"python3.10", "-I", "-u", "workbench.py"}, {"python", "--", file},
		{"node", file}, {"bun", "run", file}, {"ruby3.1", file}, {"php8.3", "-f", file},
	} {
		if got := displayScript(args[0], args, dir); got != file {
			t.Errorf("missing script for %q: %q", args, got)
		}
		if got := scriptProgram(args[0], args, dir); got != "" {
			t.Errorf("display-only script used for resume: %q", got)
		}
	}
	for _, args := range [][]string{
		{"python3", "-m", file}, {"python", "-c", file}, {"node", "-e", file},
		{"php", "-r", file}, {"python", "-X", file}, {"pythonish", file},
		{"python", dir}, {"python3"}, {"ruby", "absent.rb", file},
	} {
		if got := displayScript(args[0], args, dir); got != "" {
			t.Errorf("misidentified %q as %q", args, got)
		}
	}
}
