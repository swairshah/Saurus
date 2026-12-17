package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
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

func TestAgentContextUsesOnlyExactPaneIDs(t *testing.T) {
	const id = "214f64e0-8cf7-4da7-a0b7-dd3bac6653c6"
	block := "block:" + id
	target := M{"block_id": block, "session_id": "session:" + id, "window_id": "window:" + id,
		"label": "unrelated", "cwd": "/private/file"}
	text := agentContext(block, target, true)
	for _, value := range []string{block, "session:" + id, "window:" + id, "session rename"} {
		if !strings.Contains(text, value) {
			t.Fatalf("missing %s in %s", value, text)
		}
	}
	for _, value := range []string{"unrelated", "/private/file"} {
		if strings.Contains(text, value) {
			t.Fatalf("private field in context: %s", value)
		}
	}
	for _, input := range []string{"", "block:label", block + "\nignored", "block:8178d394-a3f8-4e34-bbdf-c915e4cfa53f"} {
		got := agentContext(input, target, false)
		if strings.Contains(got, id) || strings.Contains(got, "ignored") || strings.Contains(got, "session rename") {
			t.Fatalf("unexpected identifiers: %s", got)
		}
	}
	target["window_id"] = "window:" + id + " injected"
	if strings.Contains(agentContext(block, target, false), "injected") {
		t.Fatal("accepted injected server data")
	}
	if hookConversation(strings.NewReader(`{"hook_event_name":"SessionStart","session_id":"`+id+`","prompt":"unused"}`)) != id ||
		hookConversation(strings.NewReader(`{"hook_event_name":"UserPromptSubmit","session_id":"`+id+`"}`)) != "" {
		t.Fatal("wrong conversation ID")
	}
}

func TestAgentGuideUpgradePreservesNamingAndEdits(t *testing.T) {
	base := t.TempDir()
	p := skillProfile{base: base, scope: "user", agents: []string{"pi"}}
	dir, _, _ := p.locations("pi")
	path := filepath.Join(dir, "SKILL.md")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for _, names := range []bool{false, true} {
		if err := os.WriteFile(path, []byte(originalSkillGuide(names)), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := p.apply("setup"); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(path)
		if err != nil || string(data) != skillGuide(names) {
			t.Fatal("upgrade lost naming preference", err)
		}
		if skillState(append(data, 'x')) != "foreign" {
			t.Fatal("user edits would be overwritten")
		}
	}
}

func TestAntigravityKeepsOtherHandlersAndSharedNaming(t *testing.T) {
	p := skillProfile{base: t.TempDir(), scope: "user", agents: []string{"agy"}}
	dir, hook, _ := p.locations("agy")
	if hook != filepath.Join(p.base, ".gemini/config/hooks.json") {
		t.Fatal(hook)
	}
	if err := os.MkdirAll(filepath.Dir(hook), 0700); err != nil {
		t.Fatal(err)
	}
	const other = `{"saurus":{"SessionStart":[{"type":"command","command":"echo keep-me"}],"Stop":[]},"other":{"Stop":[]}}`
	if err := os.WriteFile(hook, []byte(other), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "SKILL.md"), []byte(skillGuide(true)), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := p.apply("setup"); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(hook)
	if err != nil || !bytes.Contains(data, []byte("SessionStart --agent agy --session-naming=true")) ||
		bytes.Contains(data, []byte("UserPromptSubmit")) || !bytes.Contains(data, []byte("echo keep-me")) {
		t.Fatalf("wrong hook: %s %v", data, err)
	}
	if _, changes, err := p.plan("setup"); err != nil || len(changes) != 0 {
		t.Fatal("second setup", changes, err)
	}
	if _, err := p.apply("remove"); err != nil {
		t.Fatal(err)
	}
	data, err = os.ReadFile(hook)
	if err != nil {
		t.Fatal(err)
	}
	format := formatForAgent("agy")
	before, _, err := format.config([]byte(other))
	after, _, err2 := format.config(data)
	if err != nil || err2 != nil || !bytes.Equal(encoded(before), encoded(after)) {
		t.Fatalf("lost unrelated hooks: %s", data)
	}
	p.scope = "project"
	_, project, _ := p.locations("agy")
	if project != filepath.Join(p.base, ".agents/hooks.json") {
		t.Fatal(project)
	}
	if err := os.WriteFile(project, []byte(`{"saurus":{"SessionStart":"broken"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := p.apply("setup"); err == nil {
		t.Fatal("accepted malformed hooks")
	}
	if _, err := os.Stat(filepath.Join(dir, "SKILL.md")); !os.IsNotExist(err) {
		t.Fatal("partial install")
	}
}
