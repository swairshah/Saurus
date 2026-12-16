package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAgentDirectoryFallback(t *testing.T) {
	root, err := os.MkdirTemp("/tmp", "agent-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)
	long := filepath.Join(root, strings.Repeat("a", 80))
	if err := os.Mkdir(long, 0700); err != nil {
		t.Fatal(err)
	}
	var agent agentDirectory
	if err := agent.prepare(filepath.Join(root, "missing"), long, root); err != nil {
		t.Fatal(err)
	}
	defer agent.cleanup()
	if filepath.Dir(agent.dir) != root {
		t.Fatalf("expected a short socket path, got %s", agent.dir)
	}
	if files, err := os.ReadDir(long); err != nil || len(files) != 0 {
		t.Fatal("long socket directory was left behind", files, err)
	}
	sock, err := listenForward("unix", agent.path("f", "one"))
	if err != nil {
		t.Fatal(err)
	}
	sock.Close()
}

func TestAgentLinkFailureAllowsTerminalStartup(t *testing.T) {
	f := setup(t)
	f.d.agents.dir = filepath.Join(t.TempDir(), "missing")
	result := f.call("session.create", M{"layout": leaf("/bin/cat")})
	f.d.Lock()
	defer f.d.Unlock()
	block := f.d.blocks[str(result, "block_id")]
	if block == nil || block.PID == 0 || block.agentPath != "" {
		t.Fatal("expected a running terminal without a managed agent path")
	}
}

func TestSessionAgentLinks(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "agent-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	base := filepath.Join(dir, "local")
	l, err := net.Listen("unix", base)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	t.Setenv("SSH_AUTH_SOCK", base)
	f := setup(t)
	newSession := func(name string) M {
		return f.call("session.create", M{"label": name, "layout": leaf("/bin/cat")})
	}
	first, other := newSession("first"), newSession("other")
	sid, dst := str(first, "session_id"), str(other, "session_id")
	link := func(reply M) string {
		f.d.Lock()
		defer f.d.Unlock()
		return f.d.blocks[str(reply, "block_id")].agentPath
	}
	check := func(path, want string) {
		t.Helper()
		got, err := filepath.EvalSymlinks(path)
		real, err2 := filepath.EvalSymlinks(want)
		if err != nil || err2 != nil || got != real {
			t.Fatalf("%s points to %s instead of %s: %v / %v", path, got, real, err, err2)
		}
	}
	a, b := link(first), link(other)
	if a == b || a == base {
		t.Fatal("expected a private link for each terminal")
	}
	check(a, base)
	check(b, base)
	if info, err := os.Stat(filepath.Dir(a)); err != nil || info.Mode().Perm()&0077 != 0 {
		t.Fatal("agent directory must be private", err)
	}
	for _, spec := range []M{
		{"flavor": tunnel + ".dial", "options": M{"ssh_agent": true}},
		{"flavor": tunnel + ".listen", "options": M{"ssh_agent": true, "path": base}},
		{"flavor": tunnel + ".listen", "options": M{"ssh_agent": true, "port": 8021}},
	} {
		spec["session_id"] = sid
		if _, err := f.d.call(f.p, "session.new_block", spec); err == nil {
			t.Fatal("accepted explicit or dial endpoint for session agent", spec)
		}
	}
	params := M{"session_id": sid, "flavor": tunnel + ".listen", "options": M{"ssh_agent": true, "client_target": "/client/fixture"}}
	start := func(sid string) (string, string) {
		params["session_id"] = sid
		id := str(f.call("session.new_block", params), "block_id")
		info := f.call(tunnel+".info", M{"session_id": sid, "block_id": id})
		path := str(info, "address")
		if !flag(info, "ssh_agent", false) || str(info, "requested_path") != "" || str(info, "client_target") != "/client/fixture" {
			t.Fatal(info)
		}
		if fi, err := os.Stat(path); err != nil || fi.Mode()&os.ModeSocket == 0 || fi.Mode().Perm() != 0600 {
			t.Fatal("expected a private Unix listener", err)
		}
		return id, path
	}
	id1, route1 := start(sid)
	alias := filepath.Join(dir, "symlink")
	if err := os.Symlink(a, alias); err != nil {
		t.Fatal(err)
	}
	for _, socket := range []string{a, alias, route1} {
		if _, err := agentDialPath(socket, sid); err == nil {
			t.Fatal("accepted agent loop via", socket)
		}
	}
	if dial, err := agentDialPath(alias, dst); err != nil || dial != route1 {
		t.Fatalf("expected stable source %s before moving the window, got %s: %v", route1, dial, err)
	}
	if _, err := f.d.call(f.p, "session.new_block", params); err == nil {
		t.Fatal("two concurrent agents in one session")
	}
	check(a, route1)
	check(b, base)
	late := f.call("session.new_window", M{"session_id": sid, "layout": leaf("/bin/cat")})
	c := link(late)
	check(c, route1)
	id2, route2 := start(dst)
	check(b, route2)
	f.call("session.transfer_window", M{"session_id": sid, "window_id": first["window_id"], "to_session_id": dst})
	check(a, route2)
	check(c, route1)
	f.call("block.close", M{"session_id": sid, "block_id": id1})
	check(c, base)
	check(a, route2)
	f.call("block.close", M{"session_id": dst, "block_id": id2})
	check(a, base)
	check(b, base)
	f.call("block.close", M{"session_id": dst, "block_id": first["block_id"]})
	for _, name := range []string{a, route1, route2} {
		if _, err := os.Lstat(name); !os.IsNotExist(err) {
			t.Fatalf("stale socket or link at %s", name)
		}
	}
}

func TestAgentEnvPolicy(t *testing.T) {
	t.Setenv("SSH_AUTH_SOCK", "")
	f := setup(t)
	for _, v := range []any{nil, false, "/example/user-specified"} {
		layout := leaf("/bin/cat")
		if v != nil {
			obj(obj(layout, "block"), "options")["env"] = M{"SSH_AUTH_SOCK": v}
		}
		res := f.call("session.create", M{"layout": layout})
		f.d.Lock()
		path := f.d.blocks[str(res, "block_id")].agentPath
		f.d.Unlock()
		if v != nil {
			if path != "" {
				t.Fatal("overrode explicit environment")
			}
			continue
		}
		if _, err := os.Readlink(path); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatal("unexpected fallback agent", err)
		}
	}
}
