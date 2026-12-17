package main

import (
	"bytes"
	"encoding/json"
	"testing"

	"github.com/gorilla/websocket"
)

func TestDesktopFrameNegotiation(t *testing.T) {
	for _, msg := range []string{
		`{"method":"saurus.subscribe","payload":{"terminal_frames":0}}`,
		`{"method":"block.method","payload":{"data":"saurus.subscribe"}}`,
		`{"method":"saurus.subscribe","payload":"broken"}`,
	} {
		if string(withTerminalFrames([]byte(msg))) != msg {
			t.Fatal("modified", msg)
		}
	}
	msg := withTerminalFrames([]byte(`{"id":9007199254740993,"method":"saurus.subscribe","payload":{"state_deltas":true,"label":"試験"}}`))
	var m M
	if err := json.Unmarshal(msg, &m); err != nil {
		t.Fatal(err)
	}
	p := obj(m, "payload")
	if !bytes.Contains(msg, []byte("9007199254740993")) || str(p, "label") != "試験" || !flag(p, "state_deltas", false) || num(p, "terminal_frames", 0) != 1 {
		t.Fatal(string(msg))
	}
}

func TestDesktopTerminalFrames(t *testing.T) {
	bid := id("block")
	data := make([]byte, 65536)
	for n := range data {
		data[n] = byte(n)
	}
	for _, kind := range []byte{desktopOutput, desktopReplay, desktopDeferred} {
		for _, chunk := range [][]byte{{}, data[:1], data} {
			frame := terminalPacket(true, kind, bid, chunk)
			if len(frame) != desktopHeader+len(chunk) || desktopFrameType(frame) != websocket.BinaryMessage {
				t.Fatalf("invalid header for kind %d length %d", kind, len(chunk))
			}
			message, err := terminalJSON(frame)
			want := terminalPacket(false, kind, bid, chunk)
			if err != nil || !bytes.Equal(message, want) || desktopFrameType(want) != websocket.TextMessage {
				t.Fatalf("bridge changed the terminal message %d: %v", kind, err)
			}
		}
	}
	for _, bad := range [][]byte{nil, {1}, make([]byte, desktopHeader), append([]byte{4}, data...)} {
		if _, err := terminalJSON(bad); err == nil {
			t.Fatal("accepted malformed terminal message")
		}
	}
	if !json.Valid(terminalPacket(true, desktopOutput, "block:legacy", data)) {
		t.Fatal("legacy pane ID must use JSON")
	}
}

func TestDesktopMixedViewers(t *testing.T) {
	b := &Block{ID: id("block")}
	viewer := func(frames bool) *Peer {
		return &Peer{terminalFrames: frames, watch: map[string]*Block{b.ID: b}, out: make(chan []byte, 3)}
	}
	legacy, first, second := viewer(false), viewer(true), viewer(true)
	d := &Server{peers: map[string]*Peer{"legacy": legacy, "first": first, "second": second}}
	data := []byte("raw\x00\xff")
	d.output(b, data)
	clear(data) // the PTY can immediately reuse its read buffer
	want := encoded(M{"type": "output", "block_id": b.ID, "data": []byte("raw\x00\xff")})
	if got := <-legacy.out; !bytes.Equal(got, want) {
		t.Fatal("legacy viewer received an incompatible message")
	}
	for _, p := range []*Peer{first, second} {
		got, err := terminalJSON(<-p.out)
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("mixed output changed: %s %v", got, err)
		}
	}
}
