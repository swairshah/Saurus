package main

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"io"
	"net"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

// A bytes greeting acknowledges server output only. Until the client has
// explicitly ended its input we cannot tell how much of a request reached
// the destination. Never replay or concatenate two senders' input.
type byteStream struct {
	server    *Server
	principal string
	nonce     uint64
	peer      net.Conn
	done      chan struct{}

	// Serialize output, transport changes and the final offset. Never wait
	// for this mutex or write a frame while holding the server lock.
	mu         sync.Mutex
	key        [32]byte
	conn       *websocket.Conn
	offset     uint64
	inputDone  bool
	outputDone bool
	stopped    bool
	pending    []byte
	expiry     *time.Timer
	resumeFile chan struct{}
}

// The registry keeps the exact connection for this generation so a
// replacement can interrupt a blocked write before taking the stream lock.
type byteEndpoint struct {
	stream *byteStream
	conn   *websocket.Conn
}

func (d *Server) startBytes(conn *websocket.Conn, principal string, peer net.Conn) (*byteStream, []byte) {
	welcome, key := dataWelcome(0)
	s := &byteStream{
		server: d, principal: principal, peer: peer, done: make(chan struct{}),
		nonce: binary.LittleEndian.Uint64(welcome[24:]), key: key, conn: conn,
	}
	s.register()
	return s, welcome
}

func (s *byteStream) register() {
	d := s.server
	d.Lock()
	defer d.Unlock()
	if d.liveBytes == nil {
		d.liveBytes = make(map[[32]byte]byteEndpoint)
	}
	d.liveBytes[s.key] = byteEndpoint{s, s.conn}
}

// Caller holds the server lock. A competing claim cannot consume the new
// key, and a different principal cannot discover or invalidate this one.
func (d *Server) claimBytes(hello []byte, principal, protocol string) (byteEndpoint, byte) {
	key := sha256.Sum256(hello[1:17])
	entry, ok := d.liveBytes[key]
	if !ok {
		return byteEndpoint{}, 0
	}
	if entry.stream.principal != principal {
		return byteEndpoint{}, 1
	}
	if protocol != byteProtocol {
		return byteEndpoint{}, 7
	}
	delete(d.liveBytes, key)
	return entry, 0
}

func (s *byteStream) stop() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopLocked()
}

func (s *byteStream) stopLocked() {
	if s.stopped {
		return
	}
	s.stopped = true
	defer close(s.done)
	s.unpause()
	s.pending = nil
	s.retire()
	s.conn.Close()
	if s.peer != nil {
		s.peer.Close()
	}
}

func (s *byteStream) retire() {
	d := s.server
	d.Lock()
	if _, ok := d.liveBytes[s.key]; ok {
		delete(d.liveBytes, s.key)
		d.endStream(s.key, s.principal)
	}
	d.Unlock()
}

// Allow the peer to acknowledge completion before tearing down its socket.
// watch is the only reader once the request has finished.
func (s *byteStream) finish(code int, reason string) {
	s.mu.Lock()
	s.retire()
	conn := s.conn
	s.mu.Unlock()
	if conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(code, reason), time.Now().Add(time.Second)) == nil {
		select {
		case <-s.done:
		case <-time.After(time.Second):
		}
	}
}

const maxPausedByteStreams = 128

// Each detached writer holds at most maxPausedBytes until the original
// principal reconnects. Bound all paused writers across forwards and downloads.
func (s *byteStream) pause() {
	if s.expiry != nil {
		return
	}
	d := s.server
	d.Lock()
	if d.pausedRelays >= maxPausedByteStreams {
		d.Unlock()
		s.stopLocked()
		return
	}
	d.pausedRelays++
	d.Unlock()
	if s.peer == nil {
		// A download can suspend the producer at the last completed frame.
		// Keep its open file and archive position instead of buffering the rest.
		s.resumeFile = make(chan struct{})
	}
	conn := s.conn
	s.expiry = time.AfterFunc(reconnectWindow, func() { s.expire(conn) })
}

func (s *byteStream) expire(conn *websocket.Conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == conn && s.expiry != nil {
		s.stopLocked()
	}
}

func (s *byteStream) unpause() {
	if s.expiry == nil {
		return
	}
	s.expiry.Stop()
	s.expiry = nil
	if s.resumeFile != nil {
		close(s.resumeFile)
		s.resumeFile = nil
	}
	s.server.Lock()
	s.server.pausedRelays--
	s.server.Unlock()
}

// Once input is half-closed, still read control frames. This distinguishes
// a clean close from transport loss even while the destination is idle.
func (s *byteStream) watch(conn *websocket.Conn) {
	for {
		_, _, err := conn.ReadMessage()
		if err == nil {
			continue
		}
		s.mu.Lock()
		if !s.stopped && s.conn == conn {
			if !s.outputDone && displayInterrupted(err) {
				s.pause()
			} else {
				s.stopLocked()
			}
		}
		s.mu.Unlock()
		return
	}
}

func (s *byteStream) Write(data []byte) (int, error) {
	return writeFrames(data, s.frame)
}

func writeFrames(data []byte, send func([]byte) error) (int, error) {
	n := 0
	for len(data) > 0 {
		size := min(len(data), 65536)
		if err := send(data[:size]); err != nil {
			return n, err
		}
		n += size
		data = data[size:]
	}
	return n, nil
}

func (s *byteStream) frame(data []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for !s.stopped {
		if s.expiry == nil {
			s.conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
			err := s.conn.WriteMessage(websocket.BinaryMessage, data)
			if err == nil {
				s.offset += uint64(len(data))
				s.outputDone = len(data) == 0
				return nil
			}
			if !s.inputDone || !displayInterrupted(err) {
				return err
			}
			s.pause()
			continue
		}
		if ready := s.resumeFile; ready != nil {
			s.mu.Unlock()
			<-ready
			s.mu.Lock()
			continue
		}
		if len(data) == 0 || len(data) > maxPausedBytes-len(s.pending) {
			return net.ErrClosed
		}
		s.pending = append(s.pending, data...)
		return nil
	}
	return net.ErrClosed
}

func (e byteEndpoint) resume(conn *websocket.Conn, offset uint64) {
	e.conn.Close()
	s := e.stream
	s.mu.Lock()
	if offset != s.offset {
		reason, code := byte(3), websocket.ClosePolicyViolation
		if offset > s.offset {
			reason, code = 5, websocket.CloseProtocolError
		}
		s.stopLocked()
		s.mu.Unlock()
		s.server.finishByteStream(s.key, s.principal)
		rejectData(conn, []byte{0x82, reason}, code, "data handshake rejected")
		return
	}
	s.unpause()
	welcome, key := dataWelcome(s.nonce)
	conn.SetReadLimit(4 << 20)
	deadline := time.Now().Add(5 * time.Second)
	conn.SetWriteDeadline(deadline)
	err := conn.WriteMessage(websocket.BinaryMessage, welcome)
	if err == nil && (len(s.pending) > 0 || s.outputDone) {
		err = conn.WriteMessage(websocket.BinaryMessage, s.pending)
	}
	if err == nil {
		err = conn.WriteControl(websocket.PingMessage, []byte("1"), deadline)
	}
	if err != nil || !s.inputDone || s.outputDone || s.stopped {
		s.stopLocked()
		s.mu.Unlock()
		s.server.finishByteStream(key, s.principal)
		if err == nil {
			closeData(conn, websocket.CloseGoingAway, "data provider canceled")
		}
		return
	}
	s.offset += uint64(len(s.pending))
	s.pending = nil
	s.conn, s.key = conn, key
	s.register()
	s.mu.Unlock()
	s.watch(conn)
}

// Keep the original destination socket throughout the response, including
// when a replacement WebSocket takes over after a client half-close.
func (s *byteStream) relay(ctx context.Context, conn *websocket.Conn) {
	defer context.AfterFunc(ctx, func() { s.peer.Close(); conn.Close() })()
	conn.SetReadLimit(4 << 20)
	read := make(chan error, 1)
	go func() {
		_, err := io.Copy(s.peer, &byteSocket{conn: conn, duplex: true})
		if err == nil {
			s.mu.Lock()
			s.inputDone = true
			s.mu.Unlock()
			if h, ok := s.peer.(interface{ CloseWrite() error }); ok {
				err = h.CloseWrite()
			}
		}
		read <- err
		if err != nil {
			s.peer.Close()
			return
		}
		s.watch(conn)
	}()
	_, err := io.Copy(s, s.peer)
	if err == nil {
		err = s.frame(nil)
	}
	if err != nil {
		s.stop()
	}
	if inputErr := <-read; inputErr == nil && err == nil {
		s.finish(websocket.CloseNormalClosure, "")
	}
}
