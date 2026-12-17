package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"github.com/gorilla/websocket"
	"sync"
	"sync/atomic"
	"time"
)

// A WebSocket message may hold a fraction of a record, multiple records, or
// the final record and the first live PTY bytes. Only Ghostty validates and
// decodes the contents of the records.
type snapshotFrame struct {
	bytes  []byte
	offset int
}

const maxSnapshot = 256 << 20

func (s *snapshotFrame) feed(chunk []byte) (frame, rest []byte, err error) {
	if len(chunk) > maxSnapshot-len(s.bytes) {
		return nil, nil, fmt.Errorf("terminal snapshot exceeds size limit")
	}
	s.bytes = append(s.bytes, chunk...)
	if s.offset == 0 {
		if len(s.bytes) < 10 {
			return
		}
		if string(s.bytes[:8]) != "GHOSTSNP" || binary.LittleEndian.Uint16(s.bytes[8:]) != 1 {
			return nil, nil, fmt.Errorf("unsupported terminal snapshot")
		}
		s.offset = 10
	}
	for len(s.bytes)-s.offset >= 10 {
		rec := s.bytes[s.offset:]
		n := int(binary.LittleEndian.Uint32(rec[2:6]))
		if n > maxSnapshot-s.offset-10 {
			return nil, nil, fmt.Errorf("invalid snapshot record size")
		}
		if len(rec) < 10+n {
			return
		}
		s.offset += 10 + n
		if binary.LittleEndian.Uint16(rec) == 6 {
			return s.bytes[:s.offset], s.bytes[s.offset:], nil
		}
	}
	return
}

// Strip only server metadata qualified by the nonce for this connection.
// Other APCs, including graphics, belong to the terminal.
type metadataFilter struct{ prefix, pending []byte }

// Keep the exact boundary between PTY bytes and a resize, even if one
// message ends mid-prefix or contains multiple updates. Ordinary terminal
// output (including other APCs) passes through without an allocation.
func (f *metadataFilter) feed(data []byte, emit func([]byte, bool) error) error {
	if len(f.pending) > 0 {
		data = append(f.pending, data...)
		f.pending = nil
	}
	for len(data) > 0 {
		i := bytes.Index(data, f.prefix)
		if i < 0 {
			if j := bytes.LastIndexByte(data, 27); j >= 0 && bytes.HasPrefix(f.prefix, data[j:]) {
				f.pending = bytes.Clone(data[j:])
				data = data[:j]
			}
			if len(data) > 0 {
				return emit(data, false)
			}
			break
		}
		if i > 0 {
			if err := emit(data[:i], false); err != nil {
				return err
			}
			data = data[i:]
		}
		j := bytes.Index(data, []byte("\x1b\\"))
		switch {
		case j >= 0 && j < 65536:
			if err := emit(data[len(f.prefix):j], true); err != nil {
				return err
			}
			data = data[j+2:]
		case len(data) < 65536:
			f.pending = bytes.Clone(data)
			return nil
		default:
			if err := emit(data[:len(f.prefix)], false); err != nil {
				return err
			}
			data = data[len(f.prefix):]
		}
	}
	return nil
}

type terminalStream struct {
	sid string
	// Only the reader replaces the socket. Retirement can race a new
	// handshake when another tab becomes active or a pane closes.
	mu             sync.Mutex
	c              *websocket.Conn
	closed         bool
	cancelDial     context.CancelFunc
	endpoint       string
	resumeKey      [16]byte
	nonce          uint64
	filter         metadataFilter
	size           terminalSizeRequest
	clientID       string
	candidate      atomic.Pointer[gridCandidate]
	aligned        atomic.Bool // reader has followed the original viewport without a grid mismatch
	initialGrid    chan bool   // first resize marker for an activation queued before replay
	gridChecked    bool        // only accessed by sequential handoffs
	awaitingReplay bool
	measuring      bool // this initial snapshot may precede the first measured resize
	first          <-chan snapshotRead
}

// Keep the framing cursor and any live bytes after the last record. A
// speculative read can hand over between records or in the middle of one.
type snapshotRead struct {
	snapshotFrame
	frame, rest []byte
	err         error
}

func (v *snapshotRead) read(c *websocket.Conn, limit, ahead int) {
	for v.err == nil && v.frame == nil && len(v.bytes) < ahead {
		kind, data, err := c.ReadMessage()
		switch {
		case err != nil:
			v.err = err
		case kind != websocket.BinaryMessage:
			v.err = fmt.Errorf("expected binary terminal message")
		case len(data) > limit-len(v.bytes):
			v.err = fmt.Errorf("terminal snapshot exceeds size limit")
		default:
			v.frame, v.rest, v.err = v.feed(data)
		}
	}
}

// Start draining the socket while AppKit measures the pane. Stop at the
// end of the snapshot or after a bounded prefix of a long history. The
// authenticated socket already limits each individual WebSocket message.
func (s *terminalStream) startSnapshot() {
	first := make(chan snapshotRead, 1)
	s.first = first
	c := s.c
	go func() {
		var initial snapshotRead
		initial.read(c, maxSnapshot, maxReplayFrame)
		first <- initial
	}()
}

func (s *terminalStream) initialOutput(limit int, start func([]byte) error, feed func([]byte, bool) error) (uint64, error) {
	var initial snapshotRead
	if s.first != nil {
		initial = <-s.first
		s.first = nil
	}
	initial.read(s.c, limit, limit)
	if initial.err != nil {
		return 0, initial.err
	}
	if initial.frame == nil || len(initial.bytes) > limit {
		return 0, fmt.Errorf("terminal snapshot exceeds size limit")
	}
	if err := start(initial.frame); err != nil {
		return 0, err
	}
	s.c.SetReadDeadline(time.Time{})
	return uint64(len(initial.bytes)), s.filter.feed(initial.rest, feed)
}

type terminalDial struct {
	cancel context.CancelFunc
	ready  chan *websocket.Conn
	err    error
}

// The upgrade needs only the endpoint. An abandoned selection closes its
// connection without ever requesting a ticket or opening a terminal.
func (r *publicClient) startTerminalDial() *terminalDial {
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	d := &terminalDial{cancel: cancel, ready: make(chan *websocket.Conn)}
	go func() {
		defer close(d.ready)
		defer cancel()
		c, err := dialDataStream(ctx, r.endpoint, dataProtocol)
		if err != nil {
			d.err = err
			return
		}
		select {
		case d.ready <- c:
		case <-ctx.Done():
			c.Close()
			d.err = ctx.Err()
		case <-time.After(3 * time.Second):
			c.Close()
			d.err = context.DeadlineExceeded
		}
	}()
	return d
}

// Open a bounded group of independent data channels in parallel, with a
// single reader for control replies. Each pane keeps its own ticket, grid,
// ownership decision and authenticated connection.
const maxTerminalOpens = 8

type terminalOpen struct {
	sid, bid, mode, clientID    string
	resize                      M
	dial                        *terminalDial
	opening                     <-chan *terminalStream
	selection                   *selectedDisplay
	ticket, grid, screen, claim *controlQuery
	stream                      *terminalStream
	err                         error
}

func (r *publicClient) openGroup(group []*terminalOpen) error {
	if err := r.prepareGroup(group); err != nil {
		return err
	}
	r.greetGroup(group)
	return nil
}

func (batch *controlBatch) terminalTicket(sid, bid string) *controlQuery {
	return batch.add("data.connect", M{"session_id": sid, "block_id": bid, "data_ref_id": "terminal", "subprotocol": dataProtocol})
}

func (o *terminalOpen) queueGrid(batch *controlBatch) {
	if o.resize != nil {
		o.grid = batch.add("block.method", o.resize)
	}
	if o.mode == "interactive" {
		o.screen = batch.add("block.method", M{"session_id": o.sid, "block_id": o.bid, "method": "modes", "args": M{}})
		o.claim = o.own(batch, "request")
	} else if o.mode != "" {
		o.claim = o.own(batch, o.mode)
	}
}

// Queue each ticket, measurement and claim in order. Only the display
// connection needs the ticket. The control stream can already carry keys.
func (r *publicClient) queueGroup(batch *controlBatch, group []*terminalOpen) {
	for _, o := range group {
		if o.dial == nil {
			o.dial = r.startTerminalDial()
		}
		if o.opening == nil {
			o.ticket = batch.terminalTicket(o.sid, o.bid)
		}
		o.queueGrid(batch)
	}
}

func (r *publicClient) prepareGroup(group []*terminalOpen) error {
	var batch controlBatch
	r.queueGroup(&batch, group)
	if err := r.exchange(batch, 12*time.Second); err != nil {
		cancelGroup(group)
		return err
	}
	return r.finishGrid(group)
}

func (r *publicClient) finishGrid(group []*terminalOpen) error {
	// Request leaves another viewer's grid intact. A full-screen app needs
	// the exact local grid, so take it if the request did not make us owner.
	var claims controlBatch
	for _, o := range group {
		if o.screen == nil || str(o.screen.result, "screen") != "alternate" ||
			o.ticket != nil && o.ticket.err != nil || o.claim.err != nil || o.grid != nil && o.grid.err != nil {
			continue
		}
		owner := str(findRow(o.claim.result, "blocks", "block_id", o.bid), "owner")
		if owner == "" || owner != o.clientID {
			o.claim = o.own(&claims, "take")
		}
	}
	if err := r.exchange(claims, 12*time.Second); err != nil {
		cancelGroup(group)
		return err
	}
	for _, o := range group {
		for _, q := range []*controlQuery{o.ticket, o.grid, o.claim} {
			if q != nil && q.err != nil {
				o.err = q.err
				break
			}
		}
	}
	return nil
}

func (o *terminalOpen) cancel() {
	if o.selection != nil {
		o.selection.cancel()
	} else if o.dial != nil {
		o.dial.cancel()
	}
	if o.opening != nil {
		if stream := <-o.opening; stream != nil {
			stream.close()
		}
		o.opening = nil
	}
}

func cancelGroup(group []*terminalOpen) {
	for _, o := range group {
		o.cancel()
	}
}

// New shells, restored tabs and selected displays can already have tickets
// or greetings in flight. Finish the grid in control order while the desktop
// relays addressed keys. A late selection ticket waits for the claim.
func (r *publicClient) mountLaunch(o *terminalOpen, pending *pendingBatch, greeting <-chan *terminalStream) error {
	if greeting == nil {
		ready := make(chan *terminalStream, 1)
		go func() {
			s, _ := r.greetTerminal(o.sid, o.dial, str(o.ticket.result, "ticket"))
			ready <- s
		}()
		greeting = ready
	}
	err := r.receiveBatch(pending, 12*time.Second)
	if err == nil {
		err = r.finishGrid([]*terminalOpen{o})
	}
	if err != nil || o.err != nil {
		o.cancel()
	} else if o.selection != nil {
		close(o.selection.claimed)
	}
	stream := <-greeting
	o.cancel()
	if err != nil || o.err != nil {
		if stream != nil {
			stream.close()
		}
		return err
	}
	if stream == nil {
		// A rejected or expired ticket needs a fresh connection. Keep
		// the successful claim and never repeat the user's input.
		o.stream, o.err = r.openTerminal(o.sid, o.bid)
		return nil
	}
	stream.measuring = true
	o.stream = stream
	return nil
}

func (r *publicClient) greetGroup(group []*terminalOpen) {
	defer cancelGroup(group)
	var greetings sync.WaitGroup
	for _, o := range group {
		if o.err == nil && o.opening == nil {
			greetings.Go(func() {
				o.stream, o.err = r.greetTerminal(o.sid, o.dial, str(o.ticket.result, "ticket"))
			})
		}
	}
	greetings.Wait()
	// A speculative greeting can expire. Only the control reader may
	// redeem replacement tickets. Never repeat a resize, claim or key.
	for _, o := range group {
		if o.opening == nil || o.err != nil {
			continue
		}
		o.stream = <-o.opening
		o.opening = nil
		if o.stream != nil {
			o.stream.measuring = true
		} else {
			o.stream, o.err = r.openTerminal(o.sid, o.bid)
		}
	}
}

func (o *terminalOpen) own(batch *controlBatch, mode string) *controlQuery {
	return batch.add("session.own_block", M{"session_id": o.sid, "block_ids": []string{o.bid}, "mode": mode})
}

func (r *publicClient) greetTerminal(sid string, dial *terminalDial, ticket string) (*terminalStream, error) {
	return r.greetDisplay(context.Background(), sid, dial, ticket)
}

func (r *publicClient) greetDisplay(ctx context.Context, sid string, dial *terminalDial, ticket string) (*terminalStream, error) {
	var c *websocket.Conn
	select {
	case c = <-dial.ready:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if c == nil {
		if dial.err != context.DeadlineExceeded {
			return nil, dial.err
		}
		// A long control request can outlive the upgrade's idle window.
		var err error
		c, err = dialDataStream(ctx, r.endpoint, dataProtocol)
		if err != nil {
			return nil, err
		}
	}
	if ctx.Done() != nil {
		stop := context.AfterFunc(ctx, func() { c.Close() })
		defer stop()
	}
	welcome, err := greetDataStream(c, ticket, dataProtocol)
	if err != nil {
		return nil, err
	}
	if len(welcome) != 32 || binary.LittleEndian.Uint64(welcome[24:]) == 0 {
		c.Close()
		return nil, fmt.Errorf("invalid terminal greeting")
	}
	nonce := binary.LittleEndian.Uint64(welcome[24:])
	s := &terminalStream{sid: sid, c: c, endpoint: r.endpoint, nonce: nonce,
		filter: metadataFilter{prefix: []byte(fmt.Sprintf("\x1b_rex1;%d;", nonce))}}
	if binary.LittleEndian.Uint32(welcome[20:]) > 0 {
		copy(s.resumeKey[:], welcome[1:17])
	}
	return s, nil
}
func (r *publicClient) openTerminal(sid, bid string) (*terminalStream, error) {
	o := &terminalOpen{sid: sid, bid: bid}
	if err := r.openGroup([]*terminalOpen{o}); err != nil {
		return nil, err
	}
	return o.stream, o.err
}

var errLaunchGrid = errors.New("initial full-screen snapshot preceded the measured grid")

// Losing one display doesn't invalidate the control connection or sibling
// panes. Give a replacement one chance to deliver a complete snapshot.
// An explicit close, policy failure or malformed frame must not retry.
func (s *terminalStream) canReopen(err error) bool {
	if s.awaitingReplay {
		return false
	}
	var closed *websocket.CloseError
	return errors.Is(err, errLaunchGrid) || displayInterrupted(err) ||
		errors.As(err, &closed) && closed.Code == websocket.CloseTryAgainLater && closed.Text == reconnectTerminal
}

func (s *terminalStream) read(emit func(bool, []byte) error) error {
	cache := replayCache{stream: s}
	defer cache.discard(false)
	return s.readTerminal(maxSnapshot, func(frame []byte) error {
		// Shell history reflows. A full-screen program draws against one
		// exact grid. Check the frame itself because the program can switch
		// screens between the modes reply and the first data packet.
		replay, alternate := decodeReplay(frame, nil, s.size, s.measuring)
		if replay == nil {
			if s.measuring && alternate {
				return errLaunchGrid
			}
			return fmt.Errorf("could not restore terminal snapshot with libghostty-vt")
		}
		cache.shared = alternate
		cache.start(frame)
		return emit(true, replay)
	}, func(part []byte, metadata bool) error {
		return cache.feed(part, metadata, emit)
	})
}

// The snapshot and the live stream share one ordered reader. A resume
// counts all bytes, including those received before the pane was measured.
func (s *terminalStream) readTerminal(limit int, start func([]byte) error, feed func([]byte, bool) error) error {
	defer s.close()
	offset, err := s.initialOutput(limit, start, feed)
	if err != nil {
		return err
	}
	var resumed bool
	for {
		kind, data, e := s.c.ReadMessage()
		if e != nil {
			// Keep the parser, partial metadata, replay cache and grid alive.
			// If no data arrives after resume, fall back to a new snapshot.
			if !resumed && displayInterrupted(e) && s.resume(offset) {
				resumed = true
				continue
			}
			return e
		}
		if kind != websocket.BinaryMessage {
			return fmt.Errorf("expected binary terminal message")
		}
		if len(data) > 0 {
			resumed = false
			offset += uint64(len(data))
		}
		if err := s.filter.feed(data, feed); err != nil {
			return err
		}
	}
}
