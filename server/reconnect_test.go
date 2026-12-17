package main

import (
	"bytes"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestControlResume(t *testing.T) {
	f := setup(t)
	bid := f.create()
	sid := str(f.call("session.view", M{}), "session_id")
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	connect := func(token string) (*websocket.Conn, M) {
		t.Helper()
		dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}}
		c, _, err := dialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"/api/control", nil)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		c.SetReadDeadline(time.Now().Add(5 * time.Second))
		err = c.WriteJSON(M{"type": "hello", "api_revision": 41, "client": M{"kind": "app", "name": "fixture"}, "reconnect_token": token})
		if err != nil {
			t.Fatal(err)
		}
		var welcome M
		if err = c.ReadJSON(&welcome); err != nil {
			t.Fatal(err)
		}
		client := obj(welcome, "client")
		if str(client, "id") == "" || str(client, "reconnect_token") == "" {
			t.Fatal("missing client identity")
		}
		return c, client
	}
	c, initial := connect("")
	id, token := str(initial, "id"), str(initial, "reconnect_token")
	call := func(method string, args M) M {
		t.Helper()
		r, err := rpc(c, method, args)
		if err != nil {
			t.Fatalf("%s: %v", method, err)
		}
		return r
	}
	call("session.attach", M{"session_id": sid})
	call("session.own_block", M{"session_id": sid, "block_ids": []string{bid}, "mode": "request"})
	call("block.method", M{"session_id": sid, "block_id": bid, "method": "resize", "args": M{"columns": 95, "rows": 35, "cell_width_px": 9, "cell_height_px": 20}})
	w := call("session.new_window", M{"session_id": sid, "layout": leaf("/bin/cat")})
	call("session.close_window", M{"session_id": sid, "window_id": w["window_id"], "undoable_for_secs": 30})
	check := func(state string) M {
		t.Helper()
		for i := 0; i < 100; i++ {
			summary := findRow(f.call("client.list", M{"session_id": sid}), "clients", "client_id", id)
			if bytes.Contains(encoded(summary), []byte(token)) {
				t.Fatal("client.list leaked the reconnect token")
			}
			if str(summary, "connection_state") == state {
				return summary
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatalf("client never reached %q", state)
		return nil
	}
	before := check("connected")
	c.Close()
	lost := check("lost")
	if lost["connection_lost_at"] == nil || before["connected_at"] != lost["connected_at"] {
		t.Fatal("invalid lost-client timestamps")
	}
	if _, err := f.d.call(f.p, "client.perform", M{"client_id": id, "action": "test"}); err == nil || !strings.Contains(err.Error(), "waiting to reconnect") {
		t.Fatalf("unexpected perform error: %v", err)
	}
	var resumed M
	c, resumed = connect(token)
	if str(resumed, "id") != id || str(resumed, "reconnect_token") == token || !flag(resumed, "resumed", false) {
		t.Fatal("did not restore the original ID with a fresh token")
	}
	if after := check("connected"); after["connection_lost_at"] != nil || after["connected_at"] != before["connected_at"] {
		t.Fatal("incorrect restored metadata")
	}
	size := call("block.method", M{"session_id": sid, "block_id": bid, "method": "size", "args": M{}})
	if str(size, "owner") != id || num(size, "columns", 0) != 95 || len(list(size, "desired")) != 1 {
		t.Fatal("lost terminal size request or ownership")
	}
	if call("client.undo_close", M{})["window_id"] != w["window_id"] {
		t.Fatal("lost undo stack")
	}
	if err := c.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	check("")
}

func TestRecoveryScopeAndExpiry(t *testing.T) {
	f := setup(t)
	bid := f.create()
	r := f.call("session.view", M{})
	sid := str(r, "session_id")
	f.call("session.attach", M{"session_id": sid})
	f.call("session.own_block", M{"block_ids": []string{bid}})
	d := f.d
	d.Lock()
	defer d.Unlock()
	now := time.Now()
	token := f.p.issueReconnectToken()
	f.p.origin = "https://app.example"
	stream := &dataChannel{clientID: f.p.ID, out: make(chan []byte, 4)}
	d.blocks[bid].channels = map[*dataChannel]bool{stream: true}
	d.disconnect(f.p, true, now)
	for _, bad := range []*Peer{{origin: f.p.origin, remote: &transportPeer{principal: "ts:other"}}, {origin: "https://other.example"}} {
		if d.resume(bad, token, now) != nil {
			t.Fatal("restored across principals or origins")
		}
	}
	next := &Peer{origin: f.p.origin}
	old := d.resume(next, token, now.Add(59*time.Second))
	if old == nil || next.ID != f.p.ID || !next.attached[sid] {
		t.Fatal("lost identity before expiry")
	}
	d.peers[next.ID] = next
	d.restorePeer(next, old)
	if !d.blocks[bid].channels[stream] {
		t.Fatal("an independent data stream ended during control recovery")
	}
	rotated := next.issueReconnectToken()
	d.disconnect(next, true, now)
	if d.resume(&Peer{origin: f.p.origin}, token, now) != nil {
		t.Fatal("accepted old token after rotation")
	}
	if d.resume(&Peer{origin: f.p.origin}, rotated, now.Add(time.Minute)) != nil || len(d.lost) != 0 {
		t.Fatal("did not expire at 60 seconds")
	}
	if d.blocks[bid].channels[stream] || !bytes.Equal(stream.closeFrame, websocket.FormatCloseMessage(1001, "data provider canceled")) {
		t.Fatal("expired client retained a terminal stream")
	}
}

func TestRecoveryRespectsTakeover(t *testing.T) {
	for _, take := range []bool{false, true} {
		f := setup(t)
		bid := f.create()
		sid := str(f.call("session.view", M{}), "session_id")
		f.call("session.attach", M{"session_id": sid})
		f.call("session.own_block", M{"block_ids": []string{bid}})
		d := f.d
		d.Lock()
		b := d.blocks[bid]
		second := &Peer{ID: "other", attached: map[string]bool{sid: true}}
		d.peers[second.ID] = second
		token := f.p.issueReconnectToken()
		d.setOwnership(second, b, true, true, ownershipChanges{})
		now := time.Now()
		d.disconnect(f.p, true, now)
		if b.Owner != second.ID {
			d.Unlock()
			t.Fatal("waiting viewer did not receive control")
		}
		if take {
			d.setOwnership(second, b, true, false, ownershipChanges{})
		}
		next := &Peer{}
		old := d.resume(next, token, now)
		d.peers[next.ID] = next
		d.restorePeer(next, old)
		if (b.Owner == second.ID) != take {
			d.Unlock()
			t.Fatalf("wrong owner after takeover=%v", take)
		}
		d.setOwnership(second, b, false, false, ownershipChanges{})
		if b.Owner != next.ID {
			d.Unlock()
			t.Fatal("returning client lost its place")
		}
		d.Unlock()
	}
}

func TestTerminalClaimOrderAcrossReconnect(t *testing.T) {
	f := setup(t)
	bid := f.create()
	sid := str(f.call("session.view", M{}), "session_id")
	f.call("session.attach", M{"session_id": sid})
	d := f.d
	d.Lock()
	defer d.Unlock()
	b := d.blocks[bid]
	next := &Peer{ID: "next", attached: map[string]bool{sid: true}}
	last := &Peer{ID: "last", attached: map[string]bool{sid: true}}
	d.peers[next.ID], d.peers[last.ID] = next, last
	claim := func(p *Peer, mode, want string) {
		t.Helper()
		d.setOwnership(p, b, mode != "release", mode == "request", ownershipChanges{})
		if b.Owner != want {
			t.Fatalf("%s %s: got owner %q, want %q", p.ID, mode, b.Owner, want)
		}
	}
	claim(f.p, "take", f.p.ID)
	claim(next, "request", f.p.ID)
	claim(last, "request", f.p.ID)
	token := next.issueReconnectToken()
	now := time.Now()
	d.disconnect(next, true, now)
	resumed := &Peer{}
	old := d.resume(resumed, token, now)
	d.peers[resumed.ID] = resumed
	d.restorePeer(resumed, old)
	// A reconnect alone must not promote an older passive request.
	claim(f.p, "release", last.ID)
	claim(resumed, "take", resumed.ID)
	claim(f.p, "take", f.p.ID)
	claim(last, "request", f.p.ID)
	claim(resumed, "request", f.p.ID)
	claim(f.p, "release", resumed.ID)
	d.disconnect(resumed, true, now)
	if b.Owner != last.ID {
		t.Fatal("unavailable viewer retained control")
	}
	d.expireClients(now.Add(reconnectWindow))
	if b.hasClaim(resumed.ID) {
		t.Fatal("expired viewer retained its claim")
	}
	claim(last, "release", "")
}
