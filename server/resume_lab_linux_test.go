//go:build linux && saurus_resume_lab

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"syscall"
	"testing"
	"time"
)

// Live PTYs in the disposable arm64 guest. The regular guest tests run as
// root, for which program resume is deliberately disabled.
func TestOfflineProgramResume(t *testing.T) {
	if os.Getenv("SAURUS_TEST_OFFLINE") != "1" || os.Geteuid() != 0 {
		t.Skip("requires the offline release VM")
	}
	const home = "/tmp/restart"
	const socket = home + "/server.sock"
	const file = home + "/init.lua"
	const uid = 1200
	if err := os.Mkdir(home, 0700); err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(home)
	if err := os.Chown(home, uid, uid); err != nil {
		t.Fatal(err)
	}
	cfg := `rex.set("resume.trust.write",{command={"writer","--resume",rex.match.id},env={LAB_COLOR="keep"},flags={["--once"]="drop"}})
rex.set("resume.trust.read",{command={"viewer",rex.match.name},detect=true})`
	if err := os.WriteFile(file, []byte(cfg), 0644); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 18*time.Second)
	defer cancel()
	child := func(args ...string) *exec.Cmd {
		c := exec.CommandContext(ctx, "/saurus-arm64", args...)
		c.Dir = home
		c.Env = []string{"HOME=" + home, "SHELL=/bin/zsh", "PATH=/usr/bin:/bin", "TERM=xterm-256color", "SAURUS_HOME=" + home, "SAURUS_CONFIG=" + file, "SAURUS_SOCKET=" + socket}
		c.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: uid, Gid: uid}}
		return c
	}
	cli := func(args ...string) []byte {
		t.Helper()
		out, err := child(append([]string{"--autostart=false"}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("%s: %s: %v", args, out, err)
		}
		return out
	}
	wait := func(label string, ready func() bool) {
		t.Helper()
		for i := 0; i < 140; i++ {
			if ready() {
				return
			}
			time.Sleep(30 * time.Millisecond)
		}
		t.Fatal("timeout waiting for", label)
	}
	type job struct {
		Args  []string `json:"argv"`
		PID   int      `json:"pid"`
		Color string   `json:"color"`
		Cwd   string   `json:"cwd"`
	}
	read := func(name string) []job {
		data, _ := os.ReadFile(filepath.Join(home, name+".jsonl"))
		var jobs []job
		for _, line := range bytes.Split(data, []byte("\n")) {
			var j job
			if json.Unmarshal(line, &j) == nil {
				jobs = append(jobs, j)
			}
		}
		return jobs
	}
	for cycle := 1; cycle <= 2; cycle++ {
		func() {
			daemon := child("server", "run", "--state-dir", home+"/state", "--listen", "unix://"+socket, "--config", file)
			var log bytes.Buffer
			daemon.Stderr = &log
			if err := daemon.Start(); err != nil {
				t.Fatal(err)
			}
			defer func() {
				daemon.Process.Signal(syscall.SIGTERM)
				if err := daemon.Wait(); err != nil {
					t.Error(err)
				}
				if t.Failed() {
					t.Log(log.String())
				}
			}()
			wait("daemon", func() bool { fi, e := os.Stat(socket); return e == nil && fi.Mode()&os.ModeSocket != 0 })
			if cycle == 1 {
				cli("new", "one", "--cwd", home, "--shell=none", "--", "/usr/bin/env", "LAB_COLOR=blue", "/usr/bin/writer", "--once")
				cli("new", "two", "--cwd", home, "--shell=none", "--", "/usr/bin/viewer", "notes")
			}
			for _, name := range []string{"writer", "viewer"} {
				wait(name, func() bool { return len(read(name)) == cycle })
				if cycle == 2 {
					jobs := read(name)
					job := jobs[1]
					want, color := []string{"writer", "--resume", "case_123"}, "blue"
					if name == "viewer" {
						want, color = []string{"viewer", "notes"}, ""
					}
					if job.PID == jobs[0].PID || job.Cwd != home || !slices.Equal(job.Args, want) || job.Color != color {
						t.Fatal(jobs)
					}
				}
			}
			wait("both saved resume plans", func() bool {
				data, _ := os.ReadFile(home + "/state/state.json")
				var state diskState
				return json.Unmarshal(data, &state) == nil && len(state.Resume) == 2
			})
		}()
	}
}
