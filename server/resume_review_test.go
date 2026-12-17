package main

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestClaudeReviewOnlyAcceptsPairedLaunches(t *testing.T) {
	id := "6553e318-0b2e-45f1-86d7-ef857b7b5b1e"
	wrapper := []string{"rexstack", "claude", "--review-all"}
	agent := []string{"claude", "--settings", reviewSettings}
	for _, suffix := range [][]string{nil, {"--resume", id}} {
		if !reviewArgs(append(slices.Clone(wrapper), suffix...), append(slices.Clone(agent), suffix...)) {
			t.Errorf("rejected valid launch with %v", suffix)
		}
	}
	for _, pair := range [][2][]string{
		{wrapper[:2], agent}, {wrapper, agent[:2]}, {wrapper, {"claude", "--settings", "{}"}},
		{{"rexstack", "other", "--review-all"}, agent},
		{append(wrapper, "--resume", id), agent},
		{append(wrapper, "--resume", "bad"), append(agent, "--resume", "bad")},
		{append(wrapper, "-p", "prompt"), append(agent, "-p", "prompt")},
	} {
		if reviewArgs(pair[0], pair[1]) {
			t.Errorf("trusted unexpected arguments %v", pair)
		}
	}
}

func TestClaudeReviewRequiresInstalledPluginAndCurrentPolicy(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("SAURUS_HOME", dir)
	t.Setenv("SAURUS_CONFIG", filepath.Join(dir, "init.lua"))
	bin := filepath.Join(rexdRoot(), "bin")
	plugin := filepath.Join(rexdRoot(), "data/rexd/plugins/tornikegomareli.rex-stack/bin")
	for _, path := range []string{bin, plugin} {
		if err := os.MkdirAll(path, 0700); err != nil {
			t.Fatal(err)
		}
	}
	claude := filepath.Join(bin, "claude")
	path := filepath.Join(plugin, "rexstack")
	for _, file := range []string{path, claude, filepath.Join(dir, "rexd.lua")} {
		if err := os.WriteFile(file, []byte("fixture"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(os.Args[0], filepath.Join(bin, "rex")); err != nil {
		t.Fatal(err)
	}
	rule := defaultResumeRule("claude")
	book := resumeBook{active: []M{{"rule": rule, "name": "claude"}}}
	id := "6553e318-0b2e-45f1-86d7-ef857b7b5b1e"
	live := liveCommand{pid: 7, owner: M{"path": claude}, cwd: dir, review: "rexstack",
		argv: []string{"claude", "--settings", reviewSettings}, env: map[string]string{"PATH": bin},
		report: &Resume{PID: 7, Argv: []string{"claude", "--resume", id}, Cwd: dir, hook: true, reviewChild: 9}}
	view, saved := live.choose(&book)
	if saved == nil || saved.Review != "rexstack" || !saved.authorized(&book) ||
		str(obj(view, "owner"), "name") != "rexstack" || saved.authorized(&resumeBook{}) {
		t.Fatal(view, saved)
	}
	for _, name := range []string{"../rexstack", path, "other", "rexstack.saurus-original"} {
		bad := *saved
		bad.Review = name
		if bad.authorized(&book) {
			t.Fatal("accepted unknown launcher", name)
		}
	}
	bad := *saved
	bad.Command = append(slices.Clone(saved.Command), "--verbose")
	if bad.authorized(&book) {
		t.Fatal("accepted additional flags")
	}
	obj(rule, "flags")["--settings"] = M{"action": "drop", "values": 1.0}
	if _, changed := live.choose(&book); changed != nil || saved.authorized(&book) {
		t.Fatal("weakened review after settings change")
	}
	book.active[0]["rule"] = defaultResumeRule("claude")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if saved.authorized(&book) {
		t.Fatal("restored after plugin removal")
	}
	if err := os.Symlink(claude, path); err != nil {
		t.Fatal(err)
	}
	if saved.authorized(&book) {
		t.Fatal("restored a substituted plugin symlink")
	}
}
