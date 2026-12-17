package main

import (
	"context"
	"encoding/binary"
	"sync/atomic"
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
	deadline, _ := ctx.Deadline()
	return resumeDataStream(c, dataProtocol, &s.resumeKey, s.nonce, offset, deadline)
}

// Both public data protocols count complete binary payloads, excluding
// greetings and WebSocket framing. Never splice in a different stream.
func resumeDataStream(c *websocket.Conn, protocol string, key *[16]byte, nonce, offset uint64, deadline time.Time) bool {
	if c.Subprotocol() != protocol {
		return false
	}
	c.SetReadLimit(4 << 20)
	c.SetReadDeadline(deadline)
	c.SetWriteDeadline(deadline)
	var hello [25]byte
	hello[0] = 2
	copy(hello[1:17], key[:])
	binary.LittleEndian.PutUint64(hello[17:], offset)
	if c.WriteMessage(websocket.BinaryMessage, hello[:]) != nil {
		return false
	}
	kind, welcome, err := c.ReadMessage()
	if err != nil || kind != websocket.BinaryMessage || len(welcome) != 32 ||
		welcome[0] != 0x81 || binary.LittleEndian.Uint64(welcome[24:]) != nonce {
		return false
	}
	copy(key[:], welcome[1:17])
	c.SetWriteDeadline(time.Time{})
	c.SetReadDeadline(time.Time{})
	return true
}

// Only the reader changes transports. Forwarding may have a concurrent
// writer on the original socket until it sends the empty end-of-input frame.
type byteReceiver struct {
	ctx      context.Context
	endpoint string
	key      [16]byte
	nonce    uint64
	offset   uint64
	sentEOF  atomic.Bool
	current  *websocket.Conn
	stop     func() bool
}

func (s *byteSocket) inputConn() *websocket.Conn {
	if s.receiver != nil {
		return s.receiver.current
	}
	return s.conn
}

func (s *byteSocket) close() {
	// Local cancellation (for example a dismissed preview) is final. Tell
	// the producer to release the file instead of keeping a recovery slot.
	if r := s.receiver; r != nil && !s.duplex && !s.eof && !r.sentEOF.Load() {
		r.current.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(50*time.Millisecond))
	}
	s.disconnect()
}

func (s *byteSocket) disconnect() {
	if r := s.receiver; r != nil && r.stop != nil {
		r.stop()
	}
	s.inputConn().Close()
}

func (s *byteSocket) resumeInput() bool {
	r := s.receiver
	if r == nil || r.key == [16]byte{} || (s.duplex && !r.sentEOF.Load()) || r.ctx.Err() != nil {
		return false
	}
	s.disconnect()
	ctx, cancel := context.WithTimeout(r.ctx, 3*time.Second)
	defer cancel()
	c, err := dialDataStream(ctx, r.endpoint, byteProtocol)
	if err != nil {
		return false
	}
	r.current = c
	r.stop = context.AfterFunc(r.ctx, func() { c.Close() })
	deadline, _ := ctx.Deadline()
	return resumeDataStream(c, byteProtocol, &r.key, r.nonce, r.offset, deadline)
}
