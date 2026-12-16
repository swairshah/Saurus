package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestIdleGrace(t *testing.T) {
	d := newServer()
	start := time.Unix(10, 0)
	d.updateIdleDeadline(start)
	d.updateIdleDeadline(start.Add(3 * time.Second))
	if !d.idleDeadline.Equal(start.Add(10 * time.Second)) {
		t.Fatal("empty notifications extended idle time")
	}
	d.peers["client"] = &Peer{}
	d.updateIdleDeadline(start.Add(4 * time.Second))
	if !d.idleDeadline.IsZero() {
		t.Fatal("client did not cancel shutdown")
	}
	delete(d.peers, "client")
	d.updateIdleDeadline(start.Add(6 * time.Second))
	if !d.idleDeadline.Equal(start.Add(16 * time.Second)) {
		t.Fatal("grace was not reset")
	}
	d.Sessions = append(d.Sessions, &Session{})
	d.updateIdleDeadline(start.Add(8 * time.Second))
	if !d.idleDeadline.IsZero() {
		t.Fatal("active session did not cancel shutdown")
	}
}

func TestServerRunOptions(t *testing.T) {
	dir := t.TempDir()
	for _, k := range []string{"SAURUS_HOME", "SAURUS_CONFIG", "SAURUS_SOCKET"} {
		t.Setenv(k, "")
	}
	o, err := parseServerOptions(map[string]string{"--listen": "unix://" + dir + "/test.sock", "--state-dir": dir, "--config": dir + "/test.lua", "--no-fs": "true", "--restore": "false", "--max-windows": "0", "--max-panes": "3", "--exit-empty": "true"})
	if err != nil || !o.exitEmpty || o.maxPanes != 3 || o.maxWindows != 0 || !o.noFS || socketPath() != dir+"/test.sock" || stateDir() != dir || configPath() != dir+"/test.lua" {
		t.Fatalf("%v %v", o, err)
	}
	d := newServer()
	d.opts = o
	path := filepath.Join(dir, "state.json")
	if err = os.WriteFile(path, []byte("existing"), 0600); err != nil {
		t.Fatal(err)
	}
	if err = d.load(); err != nil {
		t.Fatal(err)
	}
	if err = d.save(); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "existing" {
		t.Fatal(string(data), err)
	}
	bare := dir + "/Studio One.sock"
	if _, err := parseServerOptions(map[string]string{"--listen": bare}); err != nil || socketPath() != bare {
		t.Fatalf("literal --listen path %q: %v", socketPath(), err)
	}
	for k, v := range map[string]string{"--listen": "http://localhost", "--extra-listen": "unix:///tmp/a", "--max-windows": "-1", "--max-blocks": "no", "--no-fs": "1.0", "--restore": "bad"} {
		if _, err := parseServerOptions(map[string]string{k: v}); err == nil {
			t.Fatal("accepted", k, v)
		}
	}
}
func TestServerCapacityAndFileControl(t *testing.T) {
	f := setup(t)
	f.d.Lock()
	f.d.opts = serverOptions{maxSessions: 1, maxWindows: 1, maxPanes: 2, maxBlocks: 3, noFS: true}
	f.d.Unlock()
	k := f.create()
	denied := func(method string, p M, reason string) {
		t.Helper()
		_, err := f.d.call(f.p, method, p)
		if err == nil || !strings.Contains(err.Error(), reason) {
			t.Fatalf("%s: %v", method, err)
		}
	}
	denied("session.create", M{}, "sessions")
	denied("session.new_window", M{}, "windows")
	denied("session.new_block", M{"flavor": files + ".fs"}, "disabled")
	if strings.Contains(string(encoded(f.call("block_creator.list", M{}))), files) || strings.Contains(string(encoded(f.call("help.all", M{}))), files) {
		t.Fatal("advertised disabled creator")
	}
	denied("session.new_split", M{"block_id": k, "layout": M{"split": M{"before": leaf("/bin/cat"), "after": leaf("/bin/cat")}}}, "panes")
	if n := len(list(f.call("session.list_blocks", M{}), "blocks")); n != 1 {
		t.Fatalf("rejected split left %d blocks", n)
	}
	f.call("session.new_split", M{"layout": leaf("/bin/cat")})
	denied("session.new_layer", M{}, "panes")
	next := str(f.call("session.new_block", M{"options": M{"command": []string{"/bin/cat"}, "shell": "none"}}), "block_id")
	denied("session.move_block", M{"block_id": next, "anchor_block_id": k}, "panes")
	denied("session.new_block", M{}, "blocks")
}
