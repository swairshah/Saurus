package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"io"
	"net"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestByteStreamHandoff(t *testing.T) {
	d := &Server{}
	first, server := testSocketPair(t, byteProtocol)
	defer first.Close()
	clientPeer, peer := net.Pipe()
	defer clientPeer.Close()
	s, hello := d.startBytes(server, "sender", peer)
	defer s.stop()
	claim := func(principal, protocol string) (byteEndpoint, byte) {
		d.Lock()
		defer d.Unlock()
		return d.claimBytes(hello, principal, protocol)
	}
	if e, reason := claim("other", byteProtocol); e.stream != nil || reason != 1 {
		t.Fatal("exposed the stream to another principal")
	}
	if e, reason := claim("sender", dataProtocol); e.stream != nil || reason != 7 {
		t.Fatal("accepted the wrong protocol")
	}
	s.inputDone = true
	if _, err := s.Write([]byte("sent")); err != nil {
		t.Fatal(err)
	}
	s.pause()
	pending := []byte("buffered")
	if _, err := s.Write(pending); err != nil {
		t.Fatal(err)
	}
	pending[0] = '!' // io.Writer must not retain the caller's buffer.
	results := make(chan byteEndpoint, 2)
	for range 2 {
		go func() { e, _ := claim("sender", byteProtocol); results <- e }()
	}
	a, b := <-results, <-results
	if (a.stream == nil) == (b.stream == nil) {
		t.Fatal("a key needs exactly one winner")
	}
	if a.stream == nil {
		a = b
	}
	next, conn := testSocketPair(t, byteProtocol)
	next.SetReadDeadline(time.Now().Add(3 * time.Second))
	done := make(chan struct{})
	go func() { defer close(done); a.resume(conn, 4) }()
	welcome := func() []byte {
		t.Helper()
		typ, data, err := next.ReadMessage()
		if err != nil || typ != websocket.BinaryMessage {
			t.Fatalf("read: %d %v", typ, err)
		}
		return data
	}
	msg := welcome()
	if len(msg) != 32 || msg[0] != 0x81 || bytes.Equal(msg[1:17], hello[1:17]) ||
		binary.LittleEndian.Uint64(msg[24:]) != s.nonce {
		t.Fatalf("changed stream identity or failed to rotate the key: %x", msg)
	}
	if string(welcome()) != "buffered" {
		t.Fatal("backlog missing or mutated")
	}
	s.expire(server) // A timer from the old socket must leave the replacement alone.
	if _, err := s.Write([]byte("next")); err != nil || string(welcome()) != "next" {
		t.Fatal("writer did not continue", err)
	}
	if d.pausedRelays != 0 || s.offset != 16 {
		t.Fatal("incorrect backlog accounting")
	}
	next.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(1000, ""), time.Now().Add(time.Second))
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("leaked the resumed reader")
	}
	if len(d.liveBytes) != 0 || len(d.endedStreams) != 1 {
		t.Fatal("unexpected number of live or retired keys")
	}
}

func TestByteStreamPauseLimits(t *testing.T) {
	for _, mode := range []string{"timeout", "limit", "overflow"} {
		t.Run(mode, func(t *testing.T) {
			d := &Server{}
			if mode == "limit" {
				d.pausedRelays = maxPausedByteStreams
			}
			initial := d.pausedRelays
			_, conn := testSocketPair(t, byteProtocol)
			client, peer := net.Pipe()
			defer client.Close()
			s, _ := d.startBytes(conn, "sender", peer)
			defer s.stop()
			s.inputDone = true
			s.pause()
			switch mode {
			case "timeout":
				s.expire(conn)
			case "overflow":
				if n, err := s.Write(make([]byte, maxPausedBytes+1)); err == nil || n != maxPausedBytes {
					t.Fatal("exceeded backlog", n, err)
				}
				s.stop()
			}
			if !s.stopped || d.pausedRelays != initial || len(d.liveBytes) != 0 || len(s.pending) != 0 {
				t.Fatal("retained queued bytes or socket after cleanup")
			}
			client.SetReadDeadline(time.Now().Add(time.Second))
			if _, err := client.Read(make([]byte, 1)); err != io.EOF {
				t.Fatalf("destination not closed: %v", err)
			}
		})
	}
}

func TestByteStreamForwardOwnerLoss(t *testing.T) {
	client, conn := testSocketPair(t, byteProtocol)
	remote, peer := net.Pipe()
	defer remote.Close()
	d := &Server{}
	s, _ := d.startBytes(conn, "sender", peer)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { defer s.stop(); s.relay(ctx, conn) }()
	if err := client.WriteMessage(websocket.BinaryMessage, []byte("request")); err != nil {
		t.Fatal(err)
	}
	// Hold the destination's read end open without consuming the request.
	// An ownership change must still release both the blocked writer and reader.
	cancel()
	select {
	case <-s.done:
	case <-time.After(2 * time.Second):
		t.Fatal("server retained the old forward")
	}
}

func TestByteStreamPausedDownload(t *testing.T) {
	// Wait for a new reader without reading the rest of the file into RAM.
	for _, mode := range []string{"resume", "expire"} {
		t.Run(mode, func(t *testing.T) {
			d := &Server{}
			_, conn := testSocketPair(t, byteProtocol)
			s, hello := d.startBytes(conn, "sender", nil)
			defer s.stop()
			s.inputDone = true
			s.pause()
			written := make(chan error, 1)
			go func() {
				_, err := s.Write([]byte("unread"))
				written <- err
			}()
			if mode == "expire" {
				s.expire(conn)
			} else {
				d.Lock()
				endpoint, reason := d.claimBytes(hello, "sender", byteProtocol)
				d.Unlock()
				if reason != 0 || endpoint.stream == nil {
					t.Fatal("lost paused file")
				}
				client, newConn := testSocketPair(t, byteProtocol)
				client.SetReadDeadline(time.Now().Add(2 * time.Second))
				go endpoint.resume(newConn, 0)
				if _, welcome, err := client.ReadMessage(); err != nil || len(welcome) != 32 || welcome[0] != 0x81 {
					t.Fatal("resume greeting", err)
				}
				if _, body, err := client.ReadMessage(); err != nil || string(body) != "unread" {
					t.Fatal("missing download suffix", err)
				}
			}
			select {
			case err := <-written:
				if (mode == "expire") != (err != nil) {
					t.Fatalf("%s: %v", mode, err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("blocked file producer")
			}
			s.stop()
			if len(d.liveBytes) != 0 || d.pausedRelays != 0 {
				t.Fatal("leaked a file reader")
			}
		})
	}
}
