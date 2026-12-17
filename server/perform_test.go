package main

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestClientReplyErrorCodes(t *testing.T) {
	f := setup(t)
	caller := &Peer{ID: "client:source", Info: M{"kind": "app"}}
	for code, status := range map[string]int{
		"invalid_value": 500, "custom_error": 500, "not_supported": 400, "refused": 403,
		"not_found": 404, "conflict": 409, "client_unavailable": 409, "too_large": 413, "timeout": 504,
	} {
		q := f.d.beginPerform(caller, M{"client_id": f.p.ID, "action": "client.setting.themes.light.palette"})
		<-f.p.out
		f.call("client.reply", M{"call_id": q.id, "error": M{"code": code, "message": "Choose a light theme"}})
		_, err := q.wait()
		if failure, ok := err.(*requestError); !ok || *failure != (requestError{code, "Choose a light theme", status}) {
			t.Fatalf("%s: got %#v, want original error with status %d", code, err, status)
		}
	}
}

func TestDesktopCommandTargets(t *testing.T) {
	f := setup(t)
	caller := &Peer{ID: id("client"), Info: M{"kind": "cli"}}
	// A human label matching a disconnected client's ID must not receive
	// commands intended for that client.
	f.p.Label = id("client")
	for _, tc := range []struct {
		input M
		code  string
	}{
		{M{"client_id": f.p.Label}, "not_found"},
		{M{"client_id": "Desk"}, "bad_request"},
		{M{"client_id": "client:123"}, "bad_request"},
		{M{"client_id": f.p.ID, "session_id": id("block")}, "bad_request"},
		{M{"client_id": f.p.ID, "block_id": "block:bad"}, "bad_request"},
	} {
		tc.input["action"] = "client.tab.next"
		q := f.d.beginPerform(caller, tc.input)
		if len(f.p.out) != 0 {
			t.Fatalf("unexpected delivery for %v", tc.input)
		}
		if _, err := q.wait(); err == nil || err.(*requestError).code != tc.code {
			t.Fatalf("request %v: got %v, want %s", tc.input, err, tc.code)
		}
	}
	upper := "client:" + strings.ToUpper(strings.TrimPrefix(f.p.ID, "client:"))
	if client := obj(f.call("client.inspect", M{"client_id": upper}), "client"); str(client, "client_id") != f.p.ID {
		t.Fatal(client)
	}
	q := f.d.beginPerform(caller, M{"client_id": upper, "action": "client.tab.next"})
	if len(f.p.out) != 1 {
		t.Fatal("missing command for uppercase UUID")
	}
	<-f.p.out
	f.call("client.reply", M{"call_id": q.id, "result": nil})
	if _, err := q.wait(); err != nil {
		t.Fatal(err)
	}
}

func TestPerformQueue(t *testing.T) {
	f := setup(t)
	p := f.p
	caller := &Peer{ID: "client:source", Info: M{"kind": "app"}}
	enqueue := func(ms float64) *performance {
		return f.d.beginPerform(caller, M{"client_id": p.ID, "action": "pane.split", "timeout_ms": ms, "requester": M{"client_id": "spoof"}})
	}
	one := enqueue(2000)
	two := enqueue(75)
	if len(p.out) != 1 {
		t.Fatal("forwarded overlapping commands")
	}
	var msg M
	if e := json.Unmarshal(<-p.out, &msg); e != nil {
		t.Fatal(e)
	}
	payload := obj(obj(msg, "payload"), "payload")
	if str(obj(payload, "requester"), "client_id") != caller.ID {
		t.Fatal("wrong requester")
	}
	select {
	case <-two.done:
		t.Fatal("queued call must not time out")
	case <-time.After(100 * time.Millisecond):
	}
	f.call("client.reply", M{"call_id": str(payload, "call_id"), "result": nil})
	if v, e := one.wait(); e != nil || str(v.(M), "performed_by") != p.ID {
		t.Fatal(v, e)
	}
	if _, e := two.wait(); e == nil || e.(*requestError).code != "timeout" {
		t.Fatal(e)
	}
	if _, e := f.d.call(f.p, "client.reply", M{"call_id": two.id, "result": nil}); e == nil ||
		e.(*requestError).status != 404 || !strings.Contains(e.Error(), two.id) {
		t.Fatal("expected a missing call error identifying the late reply", e)
	}
	pending := make([]*performance, 17)
	for i := range pending {
		pending[i] = enqueue(30000)
	}
	if _, e := enqueue(30000).wait(); e == nil || e.(*requestError).code != "client_unavailable" {
		t.Fatal(e)
	}
	f.d.Lock()
	f.d.releasePeer(p)
	f.d.Unlock()
	for _, q := range pending {
		if _, e := q.wait(); e == nil || e.(*requestError).code != "client_unavailable" || e.(*requestError).status != 409 {
			t.Fatal(e)
		}
	}
}

func TestOrderedClientKeys(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.d.Lock()
	sid := f.d.blocks[bid].Session
	f.d.Unlock()
	if err := os.WriteFile(configPath(), []byte(`
 local letters=""
 rex.bind("a",function(_,ev) letters=letters..ev.text return true end)
 rex.action{name="letters",title="Read",run=function()return letters end}
 `), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	conn, e := handshake(websocket.Dialer{Subprotocols: []string{"rex.control.v1"}}, "ws"+strings.TrimPrefix(srv.URL, "http")+"/api/control", nil)
	if e != nil {
		t.Fatal(e)
	}
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(6 * time.Second))
	if _, e = rpc(conn, "session.attach_all", M{"event_scope": "session"}); e != nil {
		t.Fatal(e)
	}
	line := ""
	for i := 0; i < 180; i++ {
		text := fmt.Sprintf("%d:é:", i)
		line += text
		if e = conn.WriteJSON(M{"type": "request", "id": fmt.Sprint(i), "method": "client.key", "payload": M{"session_id": sid, "key": M{"action": "press", "key": "key_a", "text": text}}}); e != nil {
			t.Fatal(e)
		}
	}
	if e = conn.WriteJSON(M{"type": "request", "id": "last", "method": "client.action", "payload": M{"action": "letters"}}); e != nil {
		t.Fatal(e)
	}
	for i := 0; i <= 180; {
		msg := M{}
		if e = conn.ReadJSON(&msg); e != nil {
			t.Fatal(e)
		}
		if str(msg, "type") != "response" {
			continue
		}
		if msg["error"] != nil {
			t.Fatal(msg)
		}
		payload := obj(msg, "payload")
		if i == 180 {
			if str(payload, "ordered_after") != "179" || str(payload, "result") != line {
				t.Fatal("keys out of order", payload)
			}
		} else if str(msg, "id") != fmt.Sprint(i) || !flag(payload, "handled", false) {
			t.Fatal(i, msg)
		}
		i++
	}
}

func TestMixedKeyAndTerminalWrites(t *testing.T) {
	f := setup(t)
	bid := f.create()
	f.d.Lock()
	sid := f.d.blocks[bid].Session
	f.d.Unlock()
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	conn, err := handshake(websocket.Dialer{Subprotocols: []string{"rex.control.v1"}}, "ws"+strings.TrimPrefix(srv.URL, "http")+"/api/control", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(6 * time.Second))
	if _, err := rpc(conn, "session.attach", M{"session_id": sid}); err != nil {
		t.Fatal(err)
	}
	// Read the echoed line too. A response alone does not prove PTY order.
	var line strings.Builder
	count := 0
	send := func(method string, args M) {
		t.Helper()
		args["session_id"], args["block_id"] = sid, bid
		if err := conn.WriteJSON(M{"type": "request", "id": fmt.Sprint(count), "method": method, "payload": args}); err != nil {
			t.Fatal(err)
		}
		count++
	}
	for i := 0; i < 12; i++ {
		key := M{"key": "key_a", "text": "a", "action": "press", "unshifted_codepoint": 97}
		send("client.key", M{"key": key})
		send("block.method", M{"method": "write", "args": M{"data": "b"}})
		send("block.event", M{"event": M{"type": "key", "payload": key}})
		send(terminal+".input", M{"args": M{"parts": []M{{"text": "c"}}}})
		line.WriteString("abac")
	}
	for i := 0; i < count; {
		var msg M
		if err := conn.ReadJSON(&msg); err != nil {
			t.Fatal(err)
		}
		if str(msg, "type") != "response" {
			continue
		}
		if msg["error"] != nil || msg["id"] != fmt.Sprint(i) {
			t.Fatalf("expected response %d, got %v", i, msg)
		}
		i++
	}
	f.waitFor(bid, line.String())
}

func TestDesktopSelectionExpiry(t *testing.T) {
	for _, enabled := range []bool{false, true} {
		f := setup(t)
		f.p.revision = 41
		f.call("saurus.subscribe", M{"remote_control": true, "selection_expiry": enabled})
		<-f.p.out // initial state
		caller := &Peer{ID: "client:source", Info: M{"kind": "app"}}
		one := f.d.beginPerform(caller, M{"client_id": f.p.ID, "action": "session.select", "args": M{"session_id": "session:late"}, "timeout_ms": float64(50)})
		two := f.d.beginPerform(caller, M{"client_id": f.p.ID, "action": "pane.send_key", "args": M{"key": "a"}})
		<-f.p.out // first client_perform_requested
		if _, err := one.wait(); err == nil || err.(*requestError).code != "timeout" {
			t.Fatal(err)
		}
		read := func() M {
			t.Helper()
			select {
			case raw := <-f.p.out:
				var packet M
				if err := json.Unmarshal(raw, &packet); err != nil {
					t.Fatal(err)
				}
				return packet
			case <-time.After(time.Second):
				t.Fatal("missing desktop packet")
				return nil
			}
		}
		if enabled {
			if packet := read(); str(packet, "type") != "saurus.perform_expired" || str(packet, "call_id") != one.id {
				t.Fatal(packet)
			}
		}
		packet := read()
		call := obj(obj(packet, "payload"), "payload")
		if str(call, "action") != "pane.send_key" || str(call, "call_id") == one.id {
			t.Fatal(packet)
		}
		f.call("client.reply", M{"call_id": str(call, "call_id"), "result": nil})
		if _, err := two.wait(); err != nil {
			t.Fatal(err)
		}
	}
}
