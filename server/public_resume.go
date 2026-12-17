package main

import (
	"context"
	"encoding/binary"
	"time"

	"github.com/gorilla/websocket"
)

func (s *terminalStream) close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	if s.cancelDial != nil {
		s.cancelDial()
	}
	c := s.c
	s.mu.Unlock()
	// A deliberate retirement should release the remote display immediately.
	if c != nil {
		c.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(10*time.Millisecond))
		c.Close()
	}
}

// Called only by the reader after an unexpected transport loss. A server
// without a resume key or with a different byte offset needs a new ticket.
func (s *terminalStream) resume(offset uint64) bool {
	if s.resumeKey == [16]byte{} {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return false
	}
	s.cancelDial = cancel
	s.mu.Unlock()
	s.c.Close()
	c, err := dialDataStream(ctx, s.endpoint, dataProtocol)
	if err != nil {
		return false
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		c.Close()
		return false
	}
	s.c = c
	s.cancelDial = nil
	s.mu.Unlock()
	if c.Subprotocol() != dataProtocol {
		return false
	}
	c.SetReadLimit(4 << 20)
	deadline, _ := ctx.Deadline()
	c.SetReadDeadline(deadline)
	c.SetWriteDeadline(deadline)
	var hello [25]byte
	hello[0] = 2
	copy(hello[1:17], s.resumeKey[:])
	binary.LittleEndian.PutUint64(hello[17:], offset)
	if c.WriteMessage(websocket.BinaryMessage, hello[:]) != nil {
		return false
	}
	kind, welcome, err := c.ReadMessage()
	if err != nil || kind != websocket.BinaryMessage || len(welcome) != 32 ||
		welcome[0] != 0x81 || binary.LittleEndian.Uint64(welcome[24:]) != s.nonce {
		return false
	}
	copy(s.resumeKey[:], welcome[1:17])
	c.SetWriteDeadline(time.Time{})
	c.SetReadDeadline(time.Time{})
	return true
}
