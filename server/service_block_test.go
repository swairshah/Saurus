package main

import (
	"encoding/base64"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func serviceTab(f fixture, sid, flavor string, options M) string {
	result := f.call("session.new_window", M{"session_id": sid, "layout": M{"block": M{"flavor": flavor, "options": options}}})
	return list(result, "block_ids")[0].(string)
}

func TestServicePaneHandoff(t *testing.T) {
	f := setup(t)
	sid := str(f.call("session.create", M{}), "session_id")
	f.call("session.attach", M{"session_id": sid})
	f.p.revision = 41
	p := &Peer{ID: "client:second", revision: 41}
	f.d.Lock()
	f.p.out = nil // This fixture reads state directly and has no event consumer.
	f.d.peers[p.ID] = p
	f.d.Unlock()
	other := fixture{t, f.d, p}
	other.call("session.attach", M{"session_id": sid})
	foreign := &Peer{ID: "client:foreign", revision: 41, remote: &transportPeer{principal: "other"}}
	foreign.attach(sid)
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sample"), []byte("example"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		flavor string
		opts   M
	}{
		{files + ".fs", M{"working_dir": dir}},
		{audio + ".speaker", M{}},
		{audio + ".microphone", M{}},
		{tunnel + ".dial", M{"host": "127.0.0.1", "port": 1337}},
		{tunnel + ".listen", M{"address": "127.0.0.1"}},
	} {
		bid := serviceTab(f, sid, tc.flavor, tc.opts)
		target := M{"session_id": sid, "block_id": bid}
		claim := M{"session_id": sid, "block_ids": []any{bid}, "mode": "take"}
		if _, err := f.d.call(foreign, "session.own_block", claim); err == nil {
			t.Fatal("another principal claimed", tc.flavor)
		}
		for _, m := range []string{terminal + ".reset", "client.key", "block.event"} {
			if _, err := f.d.call(f.p, m, target); err == nil {
				t.Fatalf("%s was treated as a terminal by %s", tc.flavor, m)
			}
		}
		if row := obj(other.call("session.describe_block", target), "block"); row["placement"] != "placed" || row["owner"] != f.p.ID {
			t.Fatal(row)
		}
		var ticket string
		var endpoint string
		switch tc.flavor {
		case files + ".fs":
			req := M{"session_id": sid, "block_id": bid, "method": "download_begin", "args": M{"paths": []string{"sample"}}}
			if _, err := f.d.call(p, "block.method", req); err == nil {
				t.Fatal("nonowner started a transfer")
			}
			ticket = str(f.call("block.method", req), "ticket")
		case tunnel + ".dial":
			ticket = str(f.call("data.connect", M{"session_id": sid, "block_id": bid, "data_ref_id": "conn:old", "subprotocol": byteProtocol}), "ticket")
		case tunnel + ".listen":
			endpoint = str(f.call(tunnel+".info", target), "address")
		}
		var key string
		if tc.flavor == files+".fs" || tc.flavor == tunnel+".dial" {
			raw, err := base64.RawURLEncoding.DecodeString(ticket)
			if err != nil || len(raw) != 16 {
				t.Fatal("expected a transfer ticket", err)
			}
			key = string(raw)
			f.d.Lock()
			issued := f.d.tickets[key].owner == f.p
			f.d.Unlock()
			if !issued {
				t.Fatal("ticket did not belong to the original viewer")
			}
		}
		other.call("session.own_block", claim)
		if owner := obj(f.call("session.describe_block", target), "block")["owner"]; owner != p.ID {
			t.Fatal(owner)
		}
		if key != "" {
			f.d.Lock()
			_, reason := f.d.takeTicket(key, "local", byteProtocol)
			f.d.Unlock()
			if reason == 0 {
				t.Fatal("previous owner's ticket still usable", tc.flavor)
			}
		}
		other.call("session.disown_block", claim)
		if owner := obj(f.call("session.describe_block", target), "block")["owner"]; owner != f.p.ID {
			t.Fatal(owner)
		}
		f.call("block.close", M{"session_id": sid, "block_id": bid, "undoable_for_secs": 30})
		if endpoint != "" {
			c, err := net.DialTimeout("tcp", endpoint, time.Second)
			if err != nil {
				t.Fatal(err)
			}
			c.SetReadDeadline(time.Now().Add(time.Second))
			_, err = c.Read(make([]byte, 1))
			c.Close()
			if err == nil || isNetTimeout(err) {
				t.Fatal("hidden listener accepted a stream", err)
			}
		}
		f.call("client.undo_close", M{})
		if owner := obj(f.call("session.describe_block", target), "block")["owner"]; owner != f.p.ID {
			t.Fatal(owner)
		}
		f.call("block.close", target)
		if endpoint != "" {
			if c, err := net.DialTimeout("tcp", endpoint, time.Second); err == nil {
				c.Close()
				t.Fatal("listener survived close")
			}
		}
	}
}

func TestServiceLayoutValidationAndRollback(t *testing.T) {
	f := setup(t)
	sid := str(f.call("session.create", M{}), "session_id")
	f.call("session.attach", M{"session_id": sid})
	f.p.revision = 41
	socket := filepath.Join(t.TempDir(), "listen")
	listener := M{"block": M{"flavor": tunnel + ".listen", "options": M{"path": socket}}}
	f.d.Lock()
	f.d.opts.noFS = true
	f.d.Unlock()
	for _, second := range []M{
		{"block": M{"flavor": files + ".fs"}},
		{"block": M{"flavor": tunnel + ".dial", "options": M{"path": "relative"}}},
		listener, // The second bind fails after the first listener has started.
	} {
		layout := M{"split": M{"before": listener, "after": second}}
		if _, err := f.d.call(f.p, "session.new_window", M{"session_id": sid, "layout": layout}); err == nil {
			t.Fatal("invalid layout accepted", second)
		}
		if _, err := os.Lstat(socket); !os.IsNotExist(err) {
			t.Fatal("orphaned listener", err)
		}
		if len(list(f.call("session.list_blocks", M{"session_id": sid}), "blocks")) != 0 {
			t.Fatal("orphaned block")
		}
	}
}

func TestServiceRestartBindings(t *testing.T) {
	for _, address := range []string{"*", "0.0.0.0", "::", "host.example", "192.0.2.1"} {
		if restorableForward(tunnel+".listen", M{"address": address}) {
			t.Fatalf("implicit restart would expose %q", address)
		}
	}
	if restorableForward(tunnel+".listen", M{"ssh_agent": true}) {
		t.Fatal("implicit agent route")
	}
	for _, opts := range []M{{}, {"address": "127.0.0.1"}, {"address": "::1"}, {"path": "/tmp/example.sock"}} {
		if !restorableForward(tunnel+".listen", opts) {
			t.Fatalf("refused local listener %v", opts)
		}
	}
}
