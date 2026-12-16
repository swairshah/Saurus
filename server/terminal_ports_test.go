//go:build darwin || linux

package main

import (
	"context"
	"encoding/json"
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
	// Querying first must not suppress the first event. One background pass
	// includes both PTYs, but each session only receives its own listeners.
	subscribe := func(id, sid string) *Peer {
		p := &Peer{ID: id, out: make(chan []byte, 20)}
		p.attach(sid)
		f.d.Lock()
		f.d.peers[id] = p
		f.d.Unlock()
		return p
	}
	a, b := subscribe("one", first.sid), subscribe("two", second.sid)
	now := time.Now()
	f.d.scanPorts(context.Background(), now)
	f.d.scanPorts(context.Background(), now.Add(time.Second-time.Microsecond))
	check := func(p *Peer, want service) {
		t.Helper()
		n := 0
		for len(p.out) > 0 {
			var m M
			if err := json.Unmarshal(<-p.out, &m); err != nil {
				t.Fatal(err)
			}
			payload := obj(obj(m, "payload"), "payload")
			event := obj(obj(payload, "event"), "payload")
			if str(event, "name") != "ports_changed" {
				continue
			}
			n++
			data := obj(event, "payload")
			ports := asMaps(data, "ports")
			if str(payload, "session_id") != want.sid || str(event, "block_id") != want.bid ||
				str(event, "creator_name") != terminal || len(data) != 3 || len(ports) != 1 ||
				int(num(ports[0], "port", 0)) != want.port || int(num(ports[0], "pid", 0)) != want.pid {
				t.Fatalf("wrong session or listener for %+v: %v", want, payload)
			}
		}
		if n != 1 {
			t.Fatalf("got %d listener changes for one stable service", n)
		}
	}
	check(a, first)
	check(b, second)
}

func TestPortWatcherDropsStaleReads(t *testing.T) {
	f := setup(t)
	id := f.create()
	f.d.Lock()
	defer f.d.Unlock()
	b := f.d.blocks[id]
	input := listenerResult{status: "ok", listeners: []terminalListener{{pid: b.PID, port: 8023, address: "127.0.0.1"}}}
	empty := listenerResult{status: "ok"}
	old, fresh := b.portJob(), b.portJob()
	if fresh.snapshot(input, true) == nil {
		t.Fatal("missing first port")
	}
	if old.snapshot(empty, true) != nil || len(b.ports.current) != 1 {
		t.Fatal("late empty result removed a newer listener")
	}
	if b.portJob().snapshot(listenerResult{status: "unsupported"}, true) != nil {
		t.Fatal("transient lookup failure emitted a removal")
	}
	if b.portJob().snapshot(input, true) != nil {
		t.Fatal("unchanged listeners were repeated")
	}
	if closed := b.portJob().snapshot(empty, true); closed == nil || len(asMaps(closed, "ports")) != 0 || len(asMaps(closed, "processes")) != 0 {
		t.Fatal("lost last close", closed)
	}
	if b.portJob().snapshot(empty, true) != nil {
		t.Fatal("duplicate clear")
	}
	f.p.attached = nil
	if f.d.watchesPorts(b) {
		t.Fatal("monitoring without a subscriber")
	}
	f.p.scope = "all"
	if !f.d.watchesPorts(b) {
		t.Fatal("all-sessions subscriber was skipped")
	}
	b.held = true
	if f.d.watchesPorts(b) {
		t.Fatal("undoable closed block still being polled")
	}
	b.held = false
	b.pty = nil
	if fresh.valid(f.d) {
		t.Fatal("stale worker survived a PTY change")
	}
	b.pty = fresh.pty
}
