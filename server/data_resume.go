package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"time"

	"github.com/gorilla/websocket"
)

// A display resume is distinct from a control reconnect. Count only binary
// payload bytes, including the original snapshot and in-band metadata. Never
// replay a suffix against a different parser state or a different client.
const (
	maxPausedDisplays = 128
	maxPausedBytes    = 512 << 10
)

func displayInterrupted(err error) bool {
	var op *net.OpError
	var closeErr *websocket.CloseError
	return errors.Is(err, io.ErrUnexpectedEOF) || errors.As(err, &op) ||
		errors.As(err, &closeErr) && closeErr.Code == websocket.CloseAbnormalClosure
}

// A reconnect can reach the server before the old connection reports EOF.
// Only its writer knows the final byte offset and which message was in flight.
type displayWriter struct {
	principal string
	conn      *websocket.Conn
	handoff   chan struct{}
}

type pausedDisplay struct {
	server  *Server
	key     [32]byte
	target  *terminalTicket
	until   time.Time
	offset  uint64
	backlog []byte
	pane    *Block
	stream  *dataChannel
}

// Called with the server lock, including from close, detach and Undo.
func (p *pausedDisplay) remove() {
	delete(p.server.pausedDisplays, p.key)
	delete(p.pane.channels, p.stream)
}

func (p *pausedDisplay) discard() {
	p.remove()
	p.server.endStream(p.key, p.target.principal)
}

func (p *pausedDisplay) append(data []byte) {
	if len(data) > maxPausedBytes-len(p.backlog) {
		p.discard()
		return
	}
	p.backlog = append(p.backlog, data...)
}

// Distinguish an ended stream (3) from an unknown or rotated key (1).
// Keep no open sockets, tickets or payload bytes.
type endedStream struct {
	key       [32]byte
	principal string
	until     time.Time
}

const maxEndedStreams = 1024

func (d *Server) finishByteStream(key [32]byte, principal string) {
	d.Lock()
	defer d.Unlock()
	d.endStream(key, principal)
}

func (d *Server) endStream(key [32]byte, principal string) {
	if len(d.endedStreams) == maxEndedStreams {
		d.endedStreams = d.endedStreams[1:]
	}
	d.endedStreams = append(d.endedStreams, endedStream{key, principal, time.Now().Add(reconnectWindow)})
}

func (d *Server) expireStreams(now time.Time) {
	for len(d.endedStreams) != 0 && !now.Before(d.endedStreams[0].until) {
		d.endedStreams = d.endedStreams[1:]
	}
	for _, p := range d.pausedDisplays {
		if !now.Before(p.until) {
			p.remove()
		}
	}
}

// The writer has stopped. Replace the live reader with a bounded buffer
// under the PTY lock, preserving any partial VT sequence and queued markers.
func (d *Server) pauseDisplay(t ticket, ch *dataChannel, key [32]byte, offset uint64, unsent []byte, now time.Time) {
	if ch.overflow || len(d.pausedDisplays) >= maxPausedDisplays {
		d.endStream(key, t.terminal.principal)
		return
	}
	if d.pausedDisplays == nil {
		d.pausedDisplays = make(map[[32]byte]*pausedDisplay)
	}
	p := &pausedDisplay{server: d, key: key, target: t.terminal,
		until: now.Add(reconnectWindow), offset: offset, pane: t.block}
	p.stream = &dataChannel{clientID: ch.clientID, nonce: ch.nonce, paused: p,
		pending: ch.pending, resizeSlot: ch.resizeSlot}
	d.pausedDisplays[key] = p
	t.block.channels[p.stream] = true
	p.append(unsent)
	for len(ch.out) > 0 && d.pausedDisplays[key] == p {
		p.append(<-ch.out)
	}
}

func (d *Server) resumeDisplay(hello []byte, principal, protocol string, now time.Time) (ticket, *pausedDisplay, byte) {
	key := sha256.Sum256(hello[1:17])
	if writer := d.liveDisplays[key]; writer != nil {
		if writer.principal != principal || writer.handoff != nil {
			return ticket{}, nil, 1
		}
		if protocol != dataProtocol {
			return ticket{}, nil, 7
		}
		// Stop any blocked write without holding up the PTY or other
		// viewers. The old writer installs its backlog before signalling.
		writer.handoff = make(chan struct{})
		d.Unlock()
		writer.conn.Close()
		<-writer.handoff
		d.Lock()
		delete(d.liveDisplays, key)
		now = time.Now()
	}
	p := d.pausedDisplays[key]
	if p == nil {
		for i := len(d.endedStreams) - 1; i >= 0; i-- {
			s := &d.endedStreams[i]
			if s.key == key && s.principal == principal && now.Before(s.until) {
				return ticket{}, nil, 3
			}
		}
		return ticket{}, nil, 1
	}
	if p.target.principal != principal {
		return ticket{}, nil, 1
	}
	if !now.Before(p.until) {
		p.remove()
		return ticket{}, nil, 1
	}
	if protocol != dataProtocol {
		return ticket{}, nil, 7
	}
	if b, _ := d.attachedTerminal(p.target); b == nil || b != p.pane {
		p.discard()
		return ticket{}, nil, 3
	}
	offset := binary.LittleEndian.Uint64(hello[17:])
	if offset != p.offset {
		p.discard()
		if offset > p.offset {
			return ticket{}, nil, 5
		}
		return ticket{}, nil, 3
	}
	p.remove()
	return ticket{terminal: p.target, block: p.pane}, p, 0
}

func dataWelcome(nonce uint64) ([]byte, [32]byte) {
	welcome := make([]byte, 32)
	welcome[0] = 0x81
	rand.Read(welcome[1:17])
	binary.LittleEndian.PutUint32(welcome[20:], uint32(reconnectWindow.Milliseconds()))
	if nonce == 0 {
		rand.Read(welcome[24:])
		welcome[24] |= 1
	} else {
		binary.LittleEndian.PutUint64(welcome[24:], nonce)
	}
	return welcome, sha256.Sum256(welcome[1:17])
}

func (d *Server) serveDisplay(conn *websocket.Conn, t ticket, paused *pausedDisplay) {
	b := t.block
	var nonce, offset uint64
	var initial []byte
	if paused != nil {
		nonce, offset, initial = paused.stream.nonce, paused.offset, paused.backlog
	} else {
		initial = b.ghost.render(3)
		if len(initial) == 0 {
			d.Unlock()
			rejectData(conn, []byte{0x82, 2}, websocket.ClosePolicyViolation, "data handshake rejected")
			return
		}
	}
	welcome, key := dataWelcome(nonce)
	ch := &dataChannel{
		conn: conn, clientID: t.terminal.clientID,
		out: make(chan []byte, displayQueue), nonce: binary.LittleEndian.Uint64(welcome[24:]),
	}
	if paused != nil {
		ch.pending, ch.resizeSlot = paused.stream.pending, paused.stream.resizeSlot
		if len(ch.pending) != 0 {
			ch.boundaryTimer = time.AfterFunc(250*time.Millisecond, ch.requestReplay)
		}
	} else {
		// Take the snapshot and its metadata under the same PTY lock.
		initial = append(initial, ch.metadata(b.resizeMetadata())...)
		if b.theme != nil {
			initial = append(initial, ch.metadata(b.theme.metadata)...)
		}
		if b.Exited {
			initial = append(initial, ch.metadata(b.exitMetadata())...)
		}
	}
	if b.channels == nil {
		b.channels = make(map[*dataChannel]bool)
	}
	b.channels[ch] = true
	writer := &displayWriter{principal: t.terminal.principal, conn: conn}
	if d.liveDisplays == nil {
		d.liveDisplays = make(map[[32]byte]*displayWriter)
	}
	d.liveDisplays[key] = writer
	d.Unlock()
	lost := false
	defer func() {
		d.Lock()
		defer d.Unlock()
		if writer.handoff != nil {
			defer close(writer.handoff)
		} else {
			delete(d.liveDisplays, key)
		}
		ch.stopBoundaryTimer()
		if b.channels[ch] {
			delete(b.channels, ch)
			if lost || writer.handoff != nil {
				d.pauseDisplay(t, ch, key, offset, initial, time.Now())
				return
			}
		}
		d.endStream(key, writer.principal)
	}()
	disconnected := make(chan error, 1)
	go func() {
		for {
			if _, _, err := conn.ReadMessage(); err != nil {
				disconnected <- err
				return
			}
		}
	}()
	send := func(data []byte) error {
		conn.SetWriteDeadline(time.Now().Add(15 * time.Second))
		return conn.WriteMessage(websocket.BinaryMessage, data)
	}
	if send(welcome) != nil {
		return
	}
	for len(initial) > 0 {
		n := min(len(initial), 65536)
		if err := send(initial[:n]); err != nil {
			lost = displayInterrupted(err)
			return
		}
		offset += uint64(n)
		initial = initial[n:]
	}
	initial = nil
	if paused != nil {
		if conn.WriteControl(websocket.PingMessage, []byte("1"), time.Now().Add(time.Second)) != nil {
			return
		}
	}
	for {
		select {
		case err := <-disconnected:
			lost = displayInterrupted(err)
			return
		case buf, ok := <-ch.out:
			if !ok {
				// Keep the reader alive for the peer's close acknowledgement.
				// Closing a Unix socket first can give the peer EPIPE instead.
				if conn.WriteControl(websocket.CloseMessage, ch.closeFrame, time.Now().Add(time.Second)) == nil {
					select {
					case <-disconnected:
					case <-time.After(time.Second):
					}
				}
				return
			}
			if err := send(buf); err != nil {
				// An incomplete WebSocket message is never delivered. Replay
				// the entire message before later bytes still in the queue.
				initial = buf
				lost = displayInterrupted(err)
				return
			}
			offset += uint64(len(buf))
		}
	}
}
