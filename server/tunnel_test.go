package main

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestForwardListingWhileReplacing(t *testing.T) {
	missing := errors.New("block disappeared")
	for _, change := range []string{"replaced", "unchanged", "changed twice", "list failed"} {
		t.Run(change, func(t *testing.T) {
			lists := 0
			rows, err := forwardRows("one", nil, func(method string, args M) (M, error) {
				if method == "session.list_blocks" {
					lists++
					if lists > 2 {
						t.Fatal("listing repeatedly retried")
					}
					key := "old"
					if lists == 2 {
						if change == "list failed" {
							return nil, errors.New("listing failed")
						}
						if change != "unchanged" {
							key = "new"
						}
					}
					return M{"blocks": []any{
						M{"creator_name": tunnel, "block_id": "other"},
						M{"creator_name": tunnel, "block_id": key},
					}}, nil
				}
				id := str(args, "block_id")
				if id == "old" || id == "new" && change == "changed twice" {
					return nil, missing
				}
				return M{"flavor": "listen"}, nil
			})
			if change == "replaced" {
				if err != nil || len(rows) != 2 || str(rows[1], "block_id") != "new" {
					t.Fatal(rows, err)
				}
			} else if err != missing || rows != nil {
				t.Fatal("lost original lookup error", rows, err)
			}
		})
	}
}

func TestTunnelConnectionLifetime(t *testing.T) {
	f := setup(t)
	f.create()
	sid := str(asMaps(f.call("session.list", M{}), "sessions")[0], "session_id")
	f.call("session.attach", M{"session_id": sid})
	// The reference CLI omits zero ports. The server picks a free one.
	open := func(flavor string, options M) string {
		return str(f.call("session.new_block", M{"session_id": sid, "flavor": tunnel + "." + flavor, "options": options}), "block_id")
	}
	a := open("listen", M{"address": "127.0.0.1", "client_target": "127.0.0.1:3000"})
	b := open("dial", M{"host": "127.0.0.1", "port": 3001})
	info := func(key string) M { return f.call(tunnel+".info", M{"session_id": sid, "block_id": key}) }
	addr := str(info(a), "address")
	if _, port, err := net.SplitHostPort(addr); err != nil || port == "0" {
		t.Fatal("expected a bound port", addr)
	}
	args := M{"session_id": sid, "block_ids": []any{a, b}, "mode": "request"}
	client := &Peer{ID: "client:replacement"}
	if _, err := f.d.call(client, "session.own_block", args); err == nil {
		t.Fatal("stole a live forward")
	}
	f.call("data.connect", M{"session_id": sid, "block_id": b, "data_ref_id": "conn:old", "subprotocol": byteProtocol})
	f.d.Lock()
	old := f.d.blocks[b].forward.ctx
	f.d.disconnect(f.p, true, time.Now())
	tickets := len(f.d.tickets)
	now := time.Now()
	lost := f.d.clients(sid, false)
	f.d.expireClients(now.Add(time.Minute))
	expired := f.d.clients(sid, false)
	f.d.Unlock()
	if len(lost) != 1 || str(lost[0], "connection_state") != "lost" || len(expired) != 0 {
		t.Fatal("expected one away client for both tunnels, expiring after one minute")
	}
	if old.Err() == nil || tickets != 0 {
		t.Fatal("disconnected client retained live streams or tickets")
	}
	if str(info(a), "last_owner") != f.p.ID || str(info(a), "address") != addr {
		t.Fatal("forward identity changed")
	}
	idle, err := net.DialTimeout("tcp", addr, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer idle.Close()
	idle.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := idle.Read(make([]byte, 1)); err == nil || isNetTimeout(err) {
		t.Fatalf("away forward left a new socket open: %v", err)
	}
	foreign := &Peer{ID: "client:different", remote: &transportPeer{principal: "ts:other"}}
	if _, err := f.d.call(foreign, "session.own_block", args); err == nil {
		t.Fatal("claimed a different principal's tunnel")
	}
	if _, err := f.d.call(client, "session.own_block", args); err != nil {
		t.Fatal(err)
	}
	if str(info(a), "last_owner") != client.ID || str(info(b), "last_owner") != client.ID {
		t.Fatal("stale owner")
	}
	if _, err := f.d.call(f.p, "data.connect", M{"session_id": sid, "block_id": b, "data_ref_id": "conn:old", "subprotocol": byteProtocol}); err == nil {
		t.Fatal("old peer regained access")
	}
	f.call("block.close", M{"session_id": sid, "block_id": a})
	if c, err := net.DialTimeout("tcp", addr, time.Second); err == nil {
		c.Close()
		t.Fatal("listener remained after close")
	}
}

func isNetTimeout(err error) bool {
	e, ok := err.(net.Error)
	return ok && e.Timeout()
}

func TestForwardRestartSelection(t *testing.T) {
	info := M{"flavor": "listen", "address": "/home/server/app.sock", "requested_path": "~/app.sock",
		"client_target": "localhost:4000", "last_owner": "client:gone"}
	owner := func(state, label string) M {
		return M{"connection_state": state, "info": M{"label": label}}
	}
	for _, c := range []M{owner("lost", "other"), owner("connected", "local"), owner("lost", "")} {
		if _, ok := previousMapping(info, c, "local"); ok {
			t.Fatalf("should leave this client alone: %v", c)
		}
	}
	for _, c := range []M{owner("lost", "local"), nil} {
		got, ok := previousMapping(info, c, "local")
		if !ok || got != (forwardMapping{true, "~/app.sock", "127.0.0.1:4000"}) {
			t.Fatalf("missed matching forward for %v: %v", c, got)
		}
		for _, mismatch := range []forwardMapping{
			{false, "~/app.sock", "127.0.0.1:4000"},
			{true, "/home/server/app.sock", "127.0.0.1:4000"},
			{true, "~/app.sock", "127.0.0.1:4001"},
		} {
			if got == mismatch {
				t.Fatal("matched different mapping", mismatch)
			}
		}
	}
	info["ssh_agent"] = true
	if _, ok := previousMapping(info, nil, "local"); ok {
		t.Fatal("treated agent forwarding as an ordinary socket")
	}
}

func TestForwardSockets(t *testing.T) {
	tmp, err := os.MkdirTemp("/tmp", "fwd-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tmp)
	path := filepath.Join(tmp, "private", "test.sock")
	a, b, err := parseForward("./local.sock:/tmp/server.sock", false)
	if err != nil || !filepath.IsAbs(str(a, "path")) || str(b, "path") != "/tmp/server.sock" {
		t.Fatal(a, b, err)
	}
	if _, _, err := parseForward("./server.sock:./local.sock", true); err == nil {
		t.Fatal("relative socket allowed on remote")
	}
	l, err := listenForward("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	if fi, err := os.Stat(path); err != nil || fi.Mode().Perm() != 0600 {
		t.Fatal(fi, err)
	}
	if second, err := listenForward("unix", path); err == nil {
		second.Close()
		t.Fatal("replaced live socket")
	}
	if err := l.Close(); err != nil {
		t.Fatal(err)
	}
	stale, err := net.ListenUnix("unix", &net.UnixAddr{Net: "unix", Name: path})
	if err != nil {
		t.Fatal(err)
	}
	stale.SetUnlinkOnClose(false)
	stale.Close()
	recovered, err := listenForward("unix", path)
	if err != nil {
		t.Fatal("failed to replace stale socket", err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	recovered.Close()
	if bad, err := listenForward("unix", path); err == nil {
		bad.Close()
		t.Fatal("replaced regular file")
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "keep" {
		t.Fatal("lost replacement", err)
	}
}
