package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestSkillLifecycle(t *testing.T) {
	base := t.TempDir()
	t.Setenv("CODEX_HOME", filepath.Join(base, "codex"))
	t.Setenv("CLAUDE_CONFIG_DIR", filepath.Join(base, "claude"))
	names := true
	p := skillProfile{base: base, scope: "user", agents: agentIDs, names: &names, dry: true}
	dir, hook, _ := p.locations("codex")
	file := filepath.Join(dir, "SKILL.md")
	original := []byte(`{"model":"custom","number":9007199254740993,"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"keep-me"}]}],"Stop":[]}}`)
	os.MkdirAll(filepath.Dir(hook), 0700)
	os.WriteFile(hook, original, 0600)
	if _, err := p.apply("setup"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("dry run wrote skill")
	}
	if b, _ := os.ReadFile(hook); !bytes.Equal(original, b) {
		t.Fatal("dry run modified hook")
	}
	p.dry = false
	if _, err := p.apply("setup"); err != nil {
		t.Fatal(err)
	}
	if doc, err := os.ReadFile(file); err != nil || string(doc) != skillGuide(true) {
		t.Fatal("naming preference", err)
	}
	b, err := os.ReadFile(hook)
	if err != nil || !bytes.Contains(b, []byte("9007199254740993")) || !bytes.Contains(b, []byte("keep-me")) || !bytes.Contains(b, []byte("SessionStart")) {
		t.Fatal("changed unrelated hooks", err)
	}
	p.names = nil
	if _, edits, e := p.plan("setup"); e != nil || len(edits) != 0 {
		t.Fatal("not idempotent", e, len(edits))
	}
	report, e := p.apply("status")
	if e != nil {
		t.Fatal(e)
	}
	for _, agent := range report["harnesses"].([]M) {
		for _, item := range agent["items"].([]M) {
			if item["state"] != "current" && item["state"] != "unsupported" {
				t.Fatal(item)
			}
		}
	}
	os.WriteFile(file, []byte("my copy"), 0600)
	if _, err := p.apply("setup"); err == nil {
		t.Fatal("replaced user edit")
	}
	if _, err := p.apply("remove"); err != nil {
		t.Fatal(err)
	}
	b, _ = os.ReadFile(hook)
	if !bytes.Contains(b, []byte("keep-me")) || !bytes.Contains(b, []byte("custom")) || bytes.Contains(b, []byte("saurus skill")) {
		t.Fatal("failed to remove only our entries")
	}
	if b, _ = os.ReadFile(file); string(b) != "my copy" {
		t.Fatal("removed edited skill")
	}
	if _, edits, e := p.plan("remove"); e != nil || len(edits) != 0 {
		t.Fatal(e, len(edits))
	}
	p.force = true
	if _, err := p.apply("setup"); err != nil {
		t.Fatal(err)
	}
	if _, err := p.apply("remove"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("managed skill not removed")
	}
}

func TestSkillProjectAndInvalidSettings(t *testing.T) {
	p := skillProfile{base: t.TempDir(), scope: "project", agents: []string{"codex", "claude"}}
	_, codex, reason := p.locations("codex")
	if codex != "" || reason == "" {
		t.Fatal("project hook")
	}
	dir, hook, _ := p.locations("claude")
	if filepath.Base(hook) != "settings.local.json" {
		t.Fatal(hook)
	}
	os.MkdirAll(filepath.Dir(hook), 0700)
	for _, invalid := range []string{"null", `{"hooks":null}`, `{"hooks":{"SessionStart":false}}`, `{}{}`, `{"bad"`} {
		os.WriteFile(hook, []byte(invalid), 0600)
		if _, err := p.apply("setup"); err == nil {
			t.Fatal("invalid settings accepted")
		}
		if b, _ := os.ReadFile(hook); string(b) != invalid {
			t.Fatal("changed malformed input")
		}
		if _, err := os.Stat(dir); !os.IsNotExist(err) {
			t.Fatal("partial installation")
		}
	}
}
