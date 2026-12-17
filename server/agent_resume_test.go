package main

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestAgentResumeIsLocalAndRequiresAParent(t *testing.T) {
	d := &Server{}
	if !localMethod("saurus.agent_resume") {
		t.Fatal("remote method")
	}
	for _, peer := range []*Peer{nil, {}, {local: M{}, origin: "https://site.example"}, {local: M{}, remote: &transportPeer{}}} {
		_, err := d.call(peer, "saurus.agent_resume", M{})
		if problem, ok := err.(*requestError); !ok || problem.code != "forbidden" {
			t.Errorf("nonlocal agent hook: %v", err)
		}
	}
	if agentHookProcess(0, os.Getpid()) != 0 || agentHookProcess(os.Getpid(), os.Getpid()) != 0 ||
		agentHookProcess(os.Getpid(), 1) != 0 || agentHookProcess(os.Getpid(), 0) != 0 {
		t.Fatal("allowed a missing or self-reported foreground process")
	}
	if os.Getppid() > 1 && agentHookProcess(os.Getpid(), os.Getppid()) != os.Getppid() {
		t.Fatal("immediate parent is not recognized")
	}
}

func TestAgentSessionRequiresInteractiveExecutableAndUUID(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"claude", "codex", "other", "node"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("fixture"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	id := "6553e318-0b2e-45f1-86d7-ef857b7b5b1e"
	for _, tc := range []struct {
		binary string
		args   []string
		want   []string
	}{
		{"claude", []string{"claude", "--model", "opus"}, []string{"claude", "--resume", id}},
		{"codex", []string{"codex"}, []string{"codex", "resume", id}},
		{"node", []string{"node", filepath.Join(dir, "claude")}, []string{"claude", "--resume", id}},
		{"other", []string{"claude"}, nil},
		{"node", []string{"node", "-e", "claude"}, nil},
		{"claude", []string{"claude", "--print"}, nil},
		{"claude", []string{"claude", "-p", "question"}, nil},
		{"codex", []string{"codex", "exec", "question"}, nil},
		{"codex", []string{"codex", "--model", "gpt", "review"}, nil},
	} {
		live := liveCommand{owner: M{"path": filepath.Join(dir, tc.binary)}, argv: tc.args,
			env: map[string]string{"PATH": dir}, cwd: dir}
		if got := live.agentCommand(id); !slices.Equal(got, tc.want) {
			t.Errorf("command for %q: %q", tc.args, got)
		}
		for _, bad := range []string{"", "--help", id + "\n", id + "; touch /tmp/bad"} {
			if live.agentCommand(bad) != nil {
				t.Fatal("accepted malformed ID")
			}
		}
	}
}

func TestAgentResumeHonorsLuaAndDropsPrompt(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "claude")
	if err := os.WriteFile(path, []byte("fixture"), 0700); err != nil {
		t.Fatal(err)
	}
	live := liveCommand{pid: 7, owner: M{"path": path}, cwd: dir, argv: []string{"claude", "--model", "opus", "private prompt"},
		env: map[string]string{"PATH": dir, "CLAUDE_CONFIG_DIR": dir, "ANTHROPIC_API_KEY": "private"}}
	id := "6553e318-0b2e-45f1-86d7-ef857b7b5b1e"
	live.report = &Resume{PID: 7, Argv: live.agentCommand(id), Cwd: dir, hook: true}
	rule := defaultResumeRule("claude")
	book := resumeBook{active: []M{{"rule": rule, "name": "claude"}}}
	_, saved := live.choose(&book)
	if saved == nil || !slices.Equal(saved.Command, []string{"claude", "--resume", id, "--model", "opus"}) ||
		!slices.Equal(saved.Env, []string{"CLAUDE_CONFIG_DIR=" + dir}) {
		t.Fatal(saved)
	}
	if _, bad := live.choose(&resumeBook{}); bad != nil {
		t.Fatal("agent hooks must honor disabled defaults")
	}
	rule["dir"] = t.TempDir()
	if _, bad := live.choose(&book); bad != nil {
		t.Fatal("trusted a conversation outside the configured directory")
	}
}
