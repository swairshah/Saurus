package main

import (
	"bytes"
	"encoding/base64"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestGridHandoff(t *testing.T) {
	for _, tc := range []struct {
		screen, owner   string
		reject, replace bool
		marker          string
	}{
		{"primary", "other", false, false, ""},
		{"alternate", "me", false, false, ""},
		{"alternate", "other", false, true, ""},
		{"alternate", "other", true, true, ""},
		{"alternate", "other", false, false, "applied"},
		{"alternate", "other", false, true, "unusable"},
		{"alternate", "other", false, true, "missing"},
		{"alternate", "other", true, false, "denied"},
	} {
		name := tc.screen + "-" + tc.owner
		if tc.reject {
			name += "-rejected"
		}
		if tc.marker != "" {
			name += "-" + tc.marker
		}
		t.Run(name, func(t *testing.T) {
			control, peer := testSocketPair(t, "rex.control.v1")
			r := publicConnection(control, "")
			old, _ := testSocketPair(t, dataProtocol)
			next, data := testSocketPair(t, dataProtocol)
			dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
			dial.ready <- next
			h := &gridHandoff{
				clientID: "me", old: &terminalStream{c: old}, retiring: make(chan struct{}),
				next: terminalOpen{sid: "s", bid: "b", mode: "take", dial: dial},
			}
			source := &gridCandidate{owner: tc.owner, applied: make(chan bool, 1)}
			if tc.marker != "" {
				h.old.candidate.Store(source)
			}
			done := make(chan struct{})
			go h.run(r, done)
			read := func(method string) M {
				t.Helper()
				var req M
				if err := peer.ReadJSON(&req); err != nil || req["method"] != method {
					t.Fatalf("expected %s, got %v (%v)", method, req, err)
				}
				return req
			}
			reply := func(req, payload M) {
				t.Helper()
				response := M{"type": "response", "id": req["id"], "payload": payload}
				if payload == nil {
					response["error"] = M{"message": "closed"}
				}
				if err := peer.WriteJSON(response); err != nil {
					t.Fatal(err)
				}
			}
			screen, size := read("block.method"), read("block.method")
			if obj(screen, "payload")["method"] != "modes" || obj(size, "payload")["method"] != "size" {
				t.Fatal("missing screen or ownership probe")
			}
			reply(size, M{"owner": tc.owner})
			id, err := r.sendControl("desktop:", "block.method", M{"method": "write"})
			if err != nil {
				t.Fatal(err)
			}
			reply(read("block.method"), M{"bytes_written": 1})
			select {
			case ack := <-r.desktop:
				if ack["id"] != id || h.retired() {
					t.Fatal("early retire or misrouted input")
				}
			case <-time.After(2 * time.Second):
				t.Fatal("input was blocked by the unanswered modes probe")
			}
			reply(screen, M{"screen": tc.screen})
			if tc.marker != "" {
				claim := read("session.own_block")
				if h.retired() || obj(claim, "payload")["mode"] != "take" {
					t.Fatal("original stream must remain open during takeover")
				}
				if tc.marker == "denied" {
					reply(claim, nil)
				} else {
					reply(claim, M{})
					if tc.marker != "missing" {
						source.applied <- tc.marker == "applied"
					}
				}
			}
			if tc.replace {
				ticket := read("data.connect")
				if !h.retired() {
					t.Fatal("wrong replacement order")
				}
				if tc.marker == "" {
					claim := read("session.own_block")
					if obj(claim, "payload")["mode"] != "take" {
						t.Fatal("missing takeover")
					}
					reply(claim, M{})
				}
				if tc.reject {
					reply(ticket, nil)
				} else {
					raw := bytes.Repeat([]byte{7}, 16)
					reply(ticket, M{"ticket": base64.RawURLEncoding.EncodeToString(raw)})
					if _, key, err := data.ReadMessage(); err != nil || !bytes.Equal(key, append([]byte{1}, raw...)) {
						t.Fatalf("ticket %x, %v", key, err)
					}
					welcome := make([]byte, 32)
					welcome[0], welcome[24] = 0x81, 1
					if err := data.WriteMessage(websocket.BinaryMessage, welcome); err != nil {
						t.Fatal(err)
					}
				}
			}
			select {
			case <-done:
				if h.retired() != tc.replace || (h.next.err != nil) != tc.reject ||
					(h.next.stream != nil) != (tc.replace && !tc.reject) {
					t.Fatalf("retired %v, stream %v, error %v", h.retired(), h.next.stream, h.next.err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("handoff did not finish")
			}
		})
	}
}
