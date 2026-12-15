package main

import (
	"bufio"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestServiceLifecycle(t *testing.T) {
	base := t.TempDir()
	var calls []string
	m := serviceManager{filepath.Join(base, "systemd", "user"), "/opt/test $user/100%/saurus", func(cmd string, args ...string) error {
		calls = append(calls, cmd+" "+strings.Join(args, " "))
		if cmd == "loginctl" {
			return errors.New("lingering unavailable")
		}
		return nil
	}}
	args := []string{"--max-panes", "10", "--no-fs", "--config", "/tmp/file with spaces.lua"}
	if _, err := m.change(true, true, true, args); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(m.dir); !os.IsNotExist(err) || len(calls) > 0 {
		t.Fatal("dry run modified service")
	}
	if _, err := m.change(true, true, false, args); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(calls, []string{"systemctl --user daemon-reload", "systemctl --user enable --now saurus.socket"}) {
		t.Fatal(calls)
	}
	service := filepath.Join(m.dir, "saurus.service")
	data, err := managedUnit(service)
	if err != nil || !strings.Contains(string(data), `"/opt/test $$user/100%%/saurus" "server" "run"`) || !strings.Contains(string(data), `"/tmp/file with spaces.lua"`) {
		t.Fatal(string(data), err)
	}
	result, err := m.change(true, false, false, args)
	if err != nil || str(result, "warning") == "" || len(result["updated"].([]string)) != 0 {
		t.Fatal(result, err)
	}
	if err = os.WriteFile(service, append(data, []byte("# my changes\n")...), 0600); err != nil {
		t.Fatal(err)
	}
	calls = nil
	for _, install := range []bool{true, false} {
		if _, err = m.change(install, false, false, nil); err == nil || len(calls) != 0 {
			t.Fatal("modified user-managed files")
		}
	}
	if err = os.WriteFile(service, data, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err = m.change(false, false, false, nil); err != nil {
		t.Fatal(err)
	}
	if len(calls) != 3 || calls[1] != "systemctl --user stop saurus.service" {
		t.Fatal(calls)
	}
	if _, err = m.change(false, false, false, nil); err != nil || len(calls) != 3 {
		t.Fatal(err, calls)
	}
	if _, err = os.Stat(service); !os.IsNotExist(err) {
		t.Fatal("unit not removed")
	}
	for _, args := range [][]string{{"--listen", "unix:///tmp/a"}, {"--config", "relative"}, {"--config", "/tmp/config\n[Install]"}, {"--max-windows", "-1"}} {
		if _, err = serviceUnits(m.executable, args); err == nil {
			t.Fatal("invalid unit", args)
		}
	}
	m.run = func(string, ...string) error { return errors.New("manager unavailable") }
	if _, err = m.change(true, true, false, nil); err == nil {
		t.Fatal("service manager error ignored")
	}
	if _, err = os.Stat(service); !os.IsNotExist(err) {
		t.Fatal("failed reload left units behind")
	}
}

func TestInheritedListener(t *testing.T) {
	if path := os.Getenv("SAURUS_TEST_ACTIVATED_SOCKET"); path != "" {
		t.Setenv("LISTEN_PID", strconv.Itoa(os.Getpid()))
		l, e := controlListener(path)
		if e != nil {
			t.Fatal(e)
		}
		if os.Getenv("LISTEN_PID") != "" || os.Getenv("LISTEN_FDS") != "" {
			t.Fatal("activation environment leaked")
		}
		conn, e := l.Accept()
		if e != nil {
			t.Fatal(e)
		}
		fmt.Fprintln(conn, "activated")
		conn.Close()
		l.Close()
		return
	}
	dir, e := os.MkdirTemp("/tmp", "sa-")
	if e != nil {
		t.Fatal(e)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "server.sock")
	listener, e := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if e != nil {
		t.Fatal(e)
	}
	defer listener.Close()
	for range 2 {
		f, e := listener.File()
		if e != nil {
			t.Fatal(e)
		}
		cmd := exec.Command(os.Args[0], "-test.run=^TestInheritedListener$", "-test.timeout=10s")
		if emulator := os.Getenv("SAURUS_TEST_EMULATOR"); emulator != "" {
			cmd = exec.Command(emulator, cmd.Args...)
		}
		cmd.ExtraFiles = []*os.File{f}
		cmd.Env = append(os.Environ(), "SAURUS_TEST_ACTIVATED_SOCKET="+path, "LISTEN_FDS=1")
		cmd.Stderr = os.Stderr
		cmd.Stdout = os.Stderr
		if e = cmd.Start(); e != nil {
			t.Fatal(e)
		}
		f.Close()
		c, e := net.DialTimeout("unix", path, time.Second)
		if e != nil {
			t.Fatal(e)
		}
		c.SetReadDeadline(time.Now().Add(9 * time.Second))
		text, e := bufio.NewReader(c).ReadString('\n')
		c.Close()
		if wait := cmd.Wait(); wait != nil {
			t.Fatal(wait)
		}
		if e != nil || text != "activated\n" {
			t.Fatal(e, text)
		}
		if _, e = os.Stat(path); e != nil {
			t.Fatal("manager socket removed on close", e)
		}
	}
}
