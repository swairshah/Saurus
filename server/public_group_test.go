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

// The peer withholds all control replies until it has all requests. It
// likewise waits to greet either pane until both tickets have arrived.
func TestTerminalGroupIndependentGreetings(t *testing.T) {
	peers := make(chan *websocket.Conn, 1)
	upgrader := websocket.Upgrader{Subprotocols: []string{dataProtocol}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		peer, err := upgrader.Upgrade(w, req, nil)
		if err != nil {
			t.Error(err)
			return
		}
		peers <- peer
	}))
	t.Cleanup(srv.Close)
	pair := func() (*websocket.Conn, *websocket.Conn) {
		dial := websocket.Dialer{Subprotocols: []string{dataProtocol}}
		c, _, err := dial.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
		if err != nil {
			t.Fatal(err)
		}
		peer := <-peers
		peer.SetReadDeadline(time.Now().Add(4 * time.Second))
		t.Cleanup(func() { c.Close(); peer.Close() })
		return c, peer
	}
	control, server := pair()
	r := publicConnection(control, "")
	var group []*terminalOpen
	var data []*websocket.Conn
	for _, name := range []string{"1", "2", "closed"} {
		c, peer := pair()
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
