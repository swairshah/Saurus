package main

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func testSocketPair(t *testing.T, protocol string) (*websocket.Conn, *websocket.Conn) {
	t.Helper()
	peers := make(chan *websocket.Conn, 1)
	upgrader := websocket.Upgrader{Subprotocols: []string{protocol}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		peer, err := upgrader.Upgrade(w, req, nil)
		if err != nil {
			t.Error(err)
			return
		}
		peers <- peer
	}))
	t.Cleanup(srv.Close)
	dial := websocket.Dialer{Subprotocols: []string{protocol}}
	c, _, err := dial.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	peer := <-peers
	peer.SetReadDeadline(time.Now().Add(4 * time.Second))
	t.Cleanup(func() { c.Close(); peer.Close() })
	return c, peer
}

// The peer withholds all control replies until it has all requests. It
// likewise waits to greet either pane until both tickets have arrived.
func TestTerminalGroupIndependentGreetings(t *testing.T) {
	control, server := testSocketPair(t, "rex.control.v1")
	r := publicConnection(control, "")
	var group []*terminalOpen
	var data []*websocket.Conn
	for _, name := range []string{"1", "2", "closed"} {
		c, peer := testSocketPair(t, dataProtocol)
		dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
		dial.ready <- c
		data = append(data, peer)
		group = append(group, &terminalOpen{sid: "main", bid: name, dial: dial})
	}
	done := make(chan error, 1)
	go func() { done <- r.openGroup(group) }()
	replies := []M{}
	for i, o := range group {
		var request M
		if err := server.ReadJSON(&request); err != nil {
			t.Fatal(err)
		}
		if str(obj(request, "payload"), "block_id") != o.bid {
			t.Fatal("unexpected pane", request)
		}
		reply := M{"type": "response", "id": request["id"]}
		if o.bid == "closed" {
			reply["error"] = M{"code": "not_found", "message": "pane closed"}
		} else {
			reply["payload"] = M{"ticket": base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{byte(i + 1)}, 16))}
		}
		replies = append(replies, reply)
	}
	for i := len(replies) - 1; i >= 0; i-- {
		if err := server.WriteJSON(replies[i]); err != nil {
			t.Fatal(err)
		}
	}
	for i, peer := range data[:2] {
		kind, got, err := peer.ReadMessage()
		if err != nil || kind != websocket.BinaryMessage || !bytes.Equal(got, append([]byte{1}, bytes.Repeat([]byte{byte(i + 1)}, 16)...)) {
			t.Fatalf("ticket for pane %d got %x, %v", i, got, err)
		}
	}
	for i, peer := range data[:2] {
		welcome := make([]byte, 32)
		welcome[0] = 0x81
		binary.LittleEndian.PutUint64(welcome[24:], uint64(i+1))
		if err := peer.WriteMessage(websocket.BinaryMessage, welcome); err != nil {
			t.Fatal(err)
		}
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	for i, o := range group[:2] {
		if o.err != nil || o.stream == nil || !bytes.Equal(o.stream.filter.prefix, []byte("\x1b_rex1;"+o.bid+";")) {
			t.Fatalf("pane %d lost its connection or nonce, %v", i, o.err)
		}
	}
	if group[2].err == nil || group[2].stream != nil {
		t.Fatal("accepted a rejected ticket")
	}
}

// Hold every reply until the full first mount arrives. A shared shell
// keeps its owner. Only a shared full-screen app needs a second claim.
func TestFirstInteractiveMount(t *testing.T) {
	for _, tc := range []struct {
		screen, owner string
		take          bool
	}{
		{"primary", "me", false}, {"primary", "other", false},
		{"alternate", "me", false}, {"alternate", "other", true},
		{"alternate", "", true},
	} {
		t.Run(tc.screen+"/"+tc.owner, func(t *testing.T) {
			control, peer := testSocketPair(t, controlProtocol)
			sid, bid := "session:test", "block:test"
			d := &publicDesktop{publicClient: publicConnection(control, ""), clientID: "me",
				sizes: map[string]terminalSizeRequest{}, details: map[string]M{bid: {}}}
			d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{M{"block_id": bid}}}}}}}
			done := make(chan error, 1)
			go func() {
				if _, err := d.prepareTab(M{"block_id": bid}, false); err != nil {
					done <- err
					return
				}
				// Supply a pending dial without touching any real server socket.
				d.upgrade = &terminalDial{cancel: func() {}}
				d.prepared, d.preparedAt = bid, time.Now()
				_, pending, err := d.watch(M{"blocks": []any{bid}, "interactive": bid,
					"sizes": M{bid: M{"cols": 87.0, "rows": 31.0, "cell_width_px": 9.0, "cell_height_px": 18.0}}})
				if err == nil && (pending == nil || !pending.greeting || pending.restoringSession(bid) != sid) {
					t.Error("terminal should be ready for input before its data greeting")
				}
				done <- err
			}()
			read := func() M {
				t.Helper()
				var req M
				if err := peer.ReadJSON(&req); err != nil {
					t.Fatalf("missing request: %v", err)
				}
				return req
			}
			reply := func(req, payload M) {
				t.Helper()
				if err := peer.WriteJSON(M{"type": "response", "id": req["id"], "payload": payload}); err != nil {
					t.Fatal(err)
				}
			}
			requests := map[string]M{}
			for range 4 {
				req := read()
				p := obj(req, "payload")
				requests[first(str(p, "method"), str(req, "method"))] = req
			}
			claim := requests["session.own_block"]
			if requests["modes"] == nil || requests["resize"] == nil || requests["data.connect"] == nil ||
				str(obj(claim, "payload"), "mode") != "request" {
				t.Fatalf("invalid initial batch: %v", requests)
			}
			reply(claim, M{"blocks": []M{{"block_id": bid, "owner": tc.owner}}})
			reply(requests["resize"], M{})
			reply(requests["modes"], M{"screen": tc.screen})
			reply(requests["data.connect"], M{"ticket": "test"})
			if tc.take {
				next := read()
				if str(next, "method") != "session.own_block" || str(obj(next, "payload"), "mode") != "take" {
					t.Fatalf("expected full-screen takeover, got %v", next)
				}
				reply(next, M{})
			}
			select {
			case err := <-done:
				if err != nil {
					t.Fatal(err)
				}
			case <-time.After(time.Second):
				t.Fatal("unexpected extra control request")
			}
		})
	}
}

func TestDesktopStartupRoundTrips(t *testing.T) {
	for _, flavor := range []string{"current", "legacy"} {
		t.Run(flavor, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, "")}
			sid := id("session")
			session := M{"session_id": sid, "label": "project"}
			directory := M{"sessions": []M{session}}
			view := M{"session_id": sid, "windows": []M{}}
			done := make(chan error, 1)
			go func() {
				_, err := d.subscribe(M{})
				done <- err
			}()
			respond := func(method string, payload, failure M) {
				t.Helper()
				var req M
				if err := server.ReadJSON(&req); err != nil {
					t.Fatal(err)
				}
				if req["method"] != method {
					t.Fatalf("expected %s, got %v", method, req["method"])
				}
				if (method == "session.bootstrap" || method == "session.attach_all") &&
					str(obj(req, "payload"), "event_scope") != "session" {
					t.Fatalf("%s should subscribe to session changes", method)
				}
				reply := M{"type": "response", "id": req["id"], "payload": payload}
				if failure != nil {
					reply["error"] = failure
				}
				if err := server.WriteJSON(reply); err != nil {
					t.Fatal(err)
				}
			}
			if flavor == "current" {
				respond("session.bootstrap", M{"attach_all": directory, "client_id": "test", "selected_session": M{"session": session, "view": view}}, nil)
			} else {
				respond("session.bootstrap", nil, M{"code": "not_supported", "message": "unknown method"})
			}
			respond("client.keymap", M{}, nil)
			if flavor == "legacy" {
				respond("session.attach_all", directory, nil)
				respond("session.attach", M{"view": view, "client_id": "test"}, nil)
			}
			select {
			case err := <-done:
				if err != nil || d.active != sid || !d.attached[sid] || d.clientID != "test" || str(d.views[sid], "session_id") != sid {
					t.Fatalf("bad startup result %v, active %q, client %q", err, d.active, d.clientID)
				}
			case <-time.After(3 * time.Second):
				t.Fatal("extra round trip while opening a known session")
			}
		})
	}
}

// Withhold every response until a complete group of panes has been
// requested. Return each group in reverse order, including the final pane
// that crosses the group boundary.
func TestDesktopInspectionRoundTrips(t *testing.T) {
	conn, server := testSocketPair(t, "rex.control.v1")
	d := &publicDesktop{publicClient: publicConnection(conn, ""), details: map[string]M{}}
	sid := id("session")
	var panes []any
	for range 33 {
		panes = append(panes, M{"block_id": id("block"), "creator_name": terminal})
	}
	layer := M{"layer_id": id("layer"), "blocks": panes}
	window := M{"window_id": id("window"), "layers": []any{layer}}
	d.sessions = []string{sid}
	d.attached[sid] = true
	d.views[sid] = M{"session_id": sid, "windows": []any{window}}
	done := make(chan error, 1)
	go func() {
		_, err := d.snapshot(false, nil)
		done <- err
	}()
	for _, count := range []int{32, 1} {
		var responses []M
		for range 3 * count {
			var req M
			if err := server.ReadJSON(&req); err != nil {
				t.Fatal(err)
			}
			p := obj(req, "payload")
			bid := str(p, "block_id")
			var value M
			switch str(p, "method") {
			case "process":
				value = M{"child": M{"name": "cat", "cwd": "/" + bid}}
			case "title":
				value = M{"title": bid}
			case "program_status":
				value = M{"records": []any{M{"state": "working", "msg": "work " + bid}}}
			default:
				t.Fatal("unexpected inspection", req)
			}
			responses = append(responses, M{"id": req["id"], "type": "response", "payload": value})
		}
		for i := len(responses) - 1; i >= 0; i-- {
			if err := server.WriteJSON(responses[i]); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	for _, item := range panes {
		bid := str(item.(M), "block_id")
		got := d.details[bid]
		if got["title"] != bid || got["cwd"] != "/"+bid || got["message"] != "work "+bid {
			t.Fatalf("mismatched inspection for %q: %v", bid, got)
		}
	}
}
