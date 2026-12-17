package main

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestManagedPiUsesInstalledLauncherAfterTitleChange(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	bin, cwd := filepath.Join(dir, "bin"), filepath.Join(dir, "work")
	root := filepath.Join(dir, "agent", "install")
	launcher := filepath.Join(dir, "agent", "bin", "pi")
	for _, path := range []string{bin, cwd, root, filepath.Dir(launcher)} {
		if err := os.MkdirAll(path, 0700); err != nil {
			t.Fatal(err)
		}
	}
	for _, path := range []string{launcher, filepath.Join(root, "current-version"), filepath.Join(bin, "node")} {
		if err := os.WriteFile(path, []byte("fixture"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(launcher, filepath.Join(bin, "pi")); err != nil {
		t.Fatal(err)
	}
	argv := []string{"pi", "--session", "01a285d0-8918-707e-b288-cccdc038db3c"}
	live := liveCommand{pid: 9, owner: M{"path": filepath.Join(bin, "node")}, argv: []string{"pi", ""}, cwd: cwd,
		env: map[string]string{"PATH": bin, "PI_MANAGED_INSTALL_ROOT": root}, report: &Resume{PID: 9, Argv: argv, Cwd: cwd}}
	book := resumeBook{active: []M{{"name": "pi", "rule": defaultResumeRule("pi")}}}
	_, saved := live.choose(&book)
	if saved == nil || !slices.Equal(saved.Command, argv) || saved.ProgramPath != launcher || len(saved.Env) != 0 || !saved.authorized(&book) {
		t.Fatalf("did not pin launcher: %+v", saved)
	}
	for _, change := range []func(*liveCommand){
		func(l *liveCommand) { l.argv = []string{"node", "-e", "pi"} },
		func(l *liveCommand) { l.argv = []string{"pi", "other.js"} },
		func(l *liveCommand) { l.owner = M{"path": "/bin/sh"} },
		func(l *liveCommand) { l.env = map[string]string{"PATH": bin} },
		func(l *liveCommand) { l.report = nil },
		func(l *liveCommand) { l.report = &Resume{PID: 7, Argv: argv} },
		func(l *liveCommand) { l.report = &Resume{PID: 9, Argv: []string{"pi", "--session", "../other"}} },
		func(l *liveCommand) { l.report = &Resume{PID: 9, Argv: append(slices.Clone(argv), "--tools")} },
		func(l *liveCommand) { l.cwd = bin },
		func(l *liveCommand) { l.cwd = filepath.Dir(root) },
	} {
		other := live
		change(&other)
		if _, bad := other.choose(&book); bad != nil {
			t.Errorf("accepted unverified Pi process: %+v", other)
		}
	}
	if err := os.Remove(filepath.Join(root, "current-version")); err != nil {
		t.Fatal(err)
	}
	if _, bad := live.choose(&book); bad != nil {
		t.Fatal("accepted a missing installation")
	}
}
