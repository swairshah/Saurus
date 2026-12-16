//go:build darwin || linux

package main

import (
	"fmt"
	"net"
	"os"
	"strconv"
	"testing"
	"time"
)

// This process is launched in the test server's PTY, under a waiting shell.
func runPortFixture(t *testing.T, output string) {
	socket, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	info := fmt.Sprintf("%d %d", os.Getpid(), socket.Addr().(*net.TCPAddr).Port)
	if err := os.WriteFile(output, []byte(info), 0600); err != nil {
		t.Fatal(err)
	}
	var c [1]byte
	os.Stdin.Read(c[:])
}

func TestForwardTerminalPortIsolation(t *testing.T) {
	if output := os.Getenv("SAURUS_PORT_FIXTURE"); output != "" {
		runPortFixture(t, output)
		return
	}
	args := []string{"/bin/sh", "-c", `"$@" -test.run '^TestForwardTerminalPortIsolation$' < /dev/tty & wait`, "sh"}
	if emulator := os.Getenv("SAURUS_TEST_EMULATOR"); emulator != "" {
		args = append(args, emulator)
	}
	args = append(args, os.Args[0])
	f := setup(t)
	type service struct {
		sid, bid  string
		pid, port int
	}
	start := func() service {
		path := t.TempDir() + "/ready"
		layout := leaf(args...)
		obj(obj(layout, "block"), "options")["env"] = M{"SAURUS_PORT_FIXTURE": path}
		created := f.call("session.create", M{"layout": layout})
		v := service{sid: str(created, "session_id"), bid: str(created, "block_id")}
		for range 200 {
			if data, e := os.ReadFile(path); e == nil {
				if _, e = fmt.Sscanf(string(data), "%d %d", &v.pid, &v.port); e == nil {
					return v
				}
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatalf("terminal child did not start in %s", v.bid)
		return v
	}
	first, second := start(), start()
	for _, v := range []service{first, second} {
		since := ""
		for range 2 {
			info := f.call(terminal+".ports", M{"session_id": v.sid, "block_id": v.bid})
			ports, procs := asMaps(info, "ports"), asMaps(info, "processes")
			if str(info, "status") != "ok" || len(ports) != 1 || len(procs) != 1 ||
				int(num(ports[0], "pid", 0)) != v.pid || int(num(procs[0], "pid", 0)) != v.pid {
				t.Fatalf("expected just %d, got %v", v.pid, info)
			}
			want := "127.0.0.1:" + strconv.Itoa(v.port)
			if got, err := blockForwardAddress("fixture", info); err != nil || got != want {
				t.Fatal(got, err, want)
			}
			now := str(ports[0], "first_seen_at")
			if now == "" || since != "" && now != since {
				t.Fatal("inconsistent listener timestamp", ports)
			}
			since = now
		}
	}
}
