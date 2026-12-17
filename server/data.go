package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const dataProtocol = "rex.data.terminal.v1"
const maxOutstandingTickets = 2048

// A terminal can outlive its control socket or be restored with Undo.
// Keep only identifiers in its single-use ticket. Resolve the live pane
// and session membership again when the display actually connects.
type terminalTicket struct {
	clientID, principal, sessionID, blockID string
	dataReference
}

type dataReference struct {
	name, protocol string
}

func parseDataReference(p M) (dataReference, error) {
	req := dataReference{str(p, "data_ref_id"), str(p, "subprotocol")}
	switch {
	case req.name == "":
		return req, fmt.Errorf("invalid data reference: reference is empty")
	case len(req.name) > 256:
		return req, fmt.Errorf("invalid data reference: reference is %d bytes, maximum is 256", len(req.name))
	case len(req.protocol) > 128:
		return req, fmt.Errorf("invalid data subprotocol: name is %d bytes, maximum is 128", len(req.protocol))
	}
	if _, ok := p["subprotocol"].(string); !ok && p["subprotocol"] != nil {
		return req, fmt.Errorf("invalid data subprotocol: expected a string")
	}
	// WebSocket subprotocol names use the HTTP token alphabet.
	for i := 0; i < len(req.protocol); i++ {
		c := req.protocol[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("!#$%&'*+-.^_`|~", c) >= 0) {
			return req, fmt.Errorf("invalid data subprotocol: byte 0x%02x at offset %d is not allowed", c, i)
		}
	}
	return req, nil
}

type ticket struct {
	terminal *terminalTicket
	audio    *audioPipe
	ref      string
	transfer *transfer
	block    *Block
	expires  time.Time
	owner    *Peer
}

func (d *Server) ticketFor(peer *Peer, b *Block, p M) (any, error) {
	if b.Creator == audio {
		return d.audioTicket(peer, b, p)
	}
	if b.forward != nil {
		ref := str(p, "data_ref_id")
		if b.Owner != peer.ID || str(p, "subprotocol") != byteProtocol || !strings.HasPrefix(ref, "conn:") || len(ref) > 100 {
			return nil, fmt.Errorf("invalid forwarding request")
		}
		if b.forward.l != nil {
			if _, ok := b.forward.pending.Load(ref); !ok {
				return nil, fmt.Errorf("unknown pending connection")
			}
		}
		return d.issue(peer, b, nil, ref)
	}
	if b.Creator != terminal {
		return nil, fmt.Errorf("not a terminal")
	}
	if !peer.attached[b.Session] {
		return nil, &requestError{"conflict", "stream is not attached to session " + b.Session, 409}
	}
	req, err := parseDataReference(p)
	if err != nil {
		return nil, badRequest(err.Error())
	}
	if err := d.reserveTickets(1); err != nil {
		return nil, err
	}
	return d.terminalTicket(peer, b, req), nil
}

func (d *Server) terminalTicket(peer *Peer, b *Block, req dataReference) M {
	return d.storeTicket(ticket{terminal: &terminalTicket{
		clientID: peer.ID, principal: peer.principal(),
		sessionID: b.Session, blockID: b.ID, dataReference: req,
	}})
}

func (d *Server) issue(peer *Peer, b *Block, x *transfer, refs ...string) (M, error) {
	if err := d.reserveTickets(1); err != nil {
		return nil, err
	}
	ref := ""
	if len(refs) > 0 {
		ref = refs[0]
	}
	return d.storeTicket(ticket{ref: ref, block: b, audio: b.audio, owner: peer, transfer: x}), nil
}

// The server lock spans reservation and issuance. Expire old entries once
// per batch so a large bootstrap doesn't rescan the map for every pane.
func (d *Server) reserveTickets(count int) error {
	if d.tickets == nil {
		d.tickets = map[string]ticket{}
	}
	now := time.Now()
	for k, t := range d.tickets {
		if t.expires.Before(now) || t.block != nil && t.block.closed {
			delete(d.tickets, k)
		}
	}
	if len(d.tickets)+count > maxOutstandingTickets {
		return fmt.Errorf("too many outstanding tickets")
	}
	return nil
}

func (d *Server) storeTicket(t ticket) M {
	key := make([]byte, 16)
	rand.Read(key)
	const lifetime = time.Minute
	t.expires = time.Now().Add(lifetime)
	d.tickets[string(key)] = t
	return M{"ticket": base64.RawURLEncoding.EncodeToString(key), "expires_in_ms": lifetime.Milliseconds()}
}

type dataChannel struct {
	conn          *websocket.Conn
	clientID      string
	nonce         uint64
	out           chan []byte
	closeFrame    []byte
	pending       [][]byte
	resizeSlot    int
	boundaryTimer *time.Timer
}

const reconnectTerminal = "data reconnect required"

// The stream belongs to an attached client, independently of who sizes
// the grid. An empty client ID retires the pane for every viewer. Remove
// each channel under the server lock, then let its sole writer drain PTY
// bytes and send the close frame without holding up another pane.
func (b *Block) finishStreams(clientID string) {
	for ch := range b.channels {
		if clientID != "" && ch.clientID != clientID {
			continue
		}
		delete(b.channels, ch)
		ch.stopBoundaryTimer()
		if clientID == "" {
			ch.closeFrame = websocket.FormatCloseMessage(4000, "block closed")
		} else {
			ch.closeFrame = websocket.FormatCloseMessage(websocket.CloseGoingAway, "data provider canceled")
		}
		close(ch.out)
	}
}

func (ch *dataChannel) stopBoundaryTimer() {
	if ch.boundaryTimer != nil {
		ch.boundaryTimer.Stop()
		ch.boundaryTimer = nil
	}
}

func (ch *dataChannel) requestReplay() {
	// A stalled CSI or unterminated string can leave the grid indefinitely
	// out of date. A new ticket supplies a snapshot including parser state.
	message := websocket.FormatCloseMessage(websocket.CloseTryAgainLater, reconnectTerminal)
	if err := ch.conn.WriteControl(websocket.CloseMessage, message, time.Now().Add(time.Second)); err != nil {
		ch.conn.Close()
		return
	}
	// Let the reader receive the peer's close acknowledgement. Bound the
	// lifetime of a peer that no longer reads the data socket.
	time.AfterFunc(time.Second, func() { ch.conn.Close() })
}

// A resize or theme update belongs at a precise point in the PTY stream.
// Each data connection has its own marker from the binary greeting.
func (ch *dataChannel) metadata(payload []byte) []byte {
	return []byte(fmt.Sprintf("\x1b_rex1;%d;%s\x1b\\", ch.nonce, payload))
}

func (b *Block) exitMetadata() []byte {
	return []byte(fmt.Sprintf(`{"type":"child_exited","exit_code":%d}`, b.ExitCode))
}

func (b *Block) resizeMetadata() []byte {
	var owner any
	if b.Owner != "" {
		owner = b.Owner
	}
	return encoded(struct {
		Type   string `json:"type"`
		Cols   int    `json:"cols"`
		Rows   int    `json:"rows"`
		Width  int    `json:"cell_width_px"`
		Height int    `json:"cell_height_px"`
		Owner  any    `json:"owner"`
	}{"resize", b.Cols, b.Rows, b.cellWidth, b.cellHeight, owner})
}

func (b *Block) publishMetadata(payload []byte, resize bool) {
	if len(b.channels) == 0 {
		return
	}
	b.metadataPending = !b.ghost.atGround()
	for ch := range b.channels {
		if !b.metadataPending {
			ch.push(ch.metadata(payload))
			continue
		}
		if ch.boundaryTimer == nil && ch.conn != nil {
			ch.boundaryTimer = time.AfterFunc(250*time.Millisecond, ch.requestReplay)
		}
		// Only the final size applies when no complete terminal operation
		// separates two resizes. Preserve the order of all intervening themes.
		if resize && ch.resizeSlot != 0 {
			i := ch.resizeSlot - 1
			ch.pending = append(ch.pending[:i], ch.pending[i+1:]...)
		}
		if len(ch.pending) >= cap(ch.out) {
			ch.conn.Close()
			continue
		}
		ch.pending = append(ch.pending, payload)
		if resize {
			ch.resizeSlot = len(ch.pending)
		}
	}
}

// Terminal metadata is itself an APC. An insertion inside a CSI, string or
// UTF-8 character would terminate or corrupt it. Only ask Ghostty to find
// the next complete boundary when there is something waiting to be sent.
func (b *Block) writeVT(data []byte) {
	if b.metadataPending && len(data) > 0 {
		n, ready := b.ghost.writeUntilGround(data)
		b.stream(data[:n])
		data = data[n:]
		if ready {
			for ch := range b.channels {
				ch.stopBoundaryTimer()
				for _, payload := range ch.pending {
					ch.push(ch.metadata(payload))
				}
				ch.pending, ch.resizeSlot = nil, 0
			}
			b.metadataPending = false
		}
	}
	if len(data) > 0 {
		b.ghost.write(data)
		b.stream(data)
	}
}

func (ch *dataChannel) push(buf []byte) {
	select {
	case ch.out <- buf:
	default:
		ch.conn.Close()
	}
}
func (b *Block) stream(buf []byte) {
	if len(b.channels) == 0 || len(buf) == 0 {
		return
	}
	data := append([]byte(nil), buf...)
	for ch := range b.channels {
		ch.push(data)
	}
}

// Consume a ticket under the same lock as reserving its stream. The
// failure byte is part of the binary greeting, before the WebSocket close.
func (d *Server) takeTicket(key, principal, protocol string) (ticket, byte) {
	t, ok := d.tickets[key]
	if !ok {
		return ticket{}, 1
	}
	issuedTo := t.owner.principal()
	if t.terminal != nil {
		issuedTo = t.terminal.principal
	}
	if issuedTo != principal {
		return ticket{}, 1
	}
	delete(d.tickets, key)
	if time.Now().After(t.expires) {
		return ticket{}, 1
	}
	if target := t.terminal; target != nil {
		if protocol != dataProtocol || target.protocol != "" && target.protocol != protocol {
			return ticket{}, 7
		}
		attached := false
		if p := d.peers[target.clientID]; p != nil {
			attached = p.attached[target.sessionID]
		} else if lost := d.lost[target.clientID]; lost != nil && time.Now().Before(lost.until) {
			attached = lost.attached[target.sessionID]
		}
		if !attached {
			return ticket{}, 1
		}
		b := d.blocks[target.blockID]
		if b == nil || b.closed || b.held || b.Session != target.sessionID || b.Creator != terminal {
			return ticket{}, 3
		}
		for ch := range b.channels {
			if target.name == "terminal" && ch.clientID == target.clientID {
				return ticket{}, 2
			}
		}
		t.block = b
		return t, 0
	}
	expected := byteProtocol
	if t.block.Creator == audio {
		expected = t.block.audioProtocol(t.ref)
	}
	if t.block.closed || protocol != expected {
		return ticket{}, 1
	}
	return t, 0
}

func rejectData(conn *websocket.Conn, response []byte, reason string) {
	deadline := time.Now().Add(time.Second)
	conn.SetWriteDeadline(deadline)
	if conn.WriteMessage(websocket.BinaryMessage, response) != nil {
		return
	}
	if conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.ClosePolicyViolation, reason), deadline) == nil {
		conn.SetReadDeadline(deadline)
		_, _, _ = conn.ReadMessage()
	}
}

func (d *Server) data(w http.ResponseWriter, r *http.Request) {
	up := websocket.Upgrader{CheckOrigin: d.checkOrigin, Subprotocols: []string{dataProtocol, byteProtocol, micProtocol, speakerProtocol, deviceProtocol}, HandshakeTimeout: 5 * time.Second}
	conn, err := up.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	source := remote(r)
	if source != nil {
		defer context.AfterFunc(source.ctx, func() { conn.Close() })()
	}
	conn.SetReadLimit(1024)
	conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	typ, hello, err := conn.ReadMessage()
	if err != nil || conn.Subprotocol() == "" || typ != websocket.BinaryMessage || len(hello) != 17 || hello[0] != 1 {
		return
	}
	conn.SetReadDeadline(time.Time{})
	principal := "local"
	if source != nil {
		principal = source.principal
	}
	d.Lock()
	t, reason := d.takeTicket(string(hello[1:]), principal, conn.Subprotocol())
	if reason != 0 {
		d.Unlock()
		rejectData(conn, []byte{0x82, reason}, "data handshake rejected")
		return
	}
	if t.block.Creator == audio {
		d.serveAudio(conn, t)
		return
	}
	if t.ref != "" {
		ctx := t.block.forward.ctx
		d.Unlock()
		t.block.forward.serve(ctx, conn, t.ref)
		return
	}
	if t.transfer != nil {
		d.Unlock()
		d.bytes(conn, t)
		return
	}
	welcome := make([]byte, 32)
	welcome[0] = 0x81
	rand.Read(welcome[24:])
	welcome[24] |= 1
	// A valid ticket can still name a provider the terminal doesn't
	// implement. Complete the greeting but never send it screen content.
	if t.terminal.name != "terminal" {
		d.Unlock()
		rejectData(conn, welcome, "data provider unavailable")
		return
	}
	b := t.block
	snapshot := b.ghost.render(3)
	if len(snapshot) == 0 {
		d.Unlock()
		rejectData(conn, []byte{0x82, 2}, "data handshake rejected")
		return
	}
	ch := &dataChannel{
		conn: conn, clientID: t.terminal.clientID,
		out: make(chan []byte, 256), nonce: binary.LittleEndian.Uint64(welcome[24:]),
	}
	// Capture the state under the same lock as the snapshot, before any
	// later PTY data or owner changes can reach this connection.
	snapshot = append(snapshot, ch.metadata(b.resizeMetadata())...)
	if b.theme != nil {
		snapshot = append(snapshot, ch.metadata(b.theme.metadata)...)
	}
	if b.Exited {
		snapshot = append(snapshot, ch.metadata(b.exitMetadata())...)
	}
	if b.channels == nil {
		b.channels = make(map[*dataChannel]bool)
	}
	b.channels[ch] = true
	d.Unlock()
	defer func() {
		d.Lock()
		ch.stopBoundaryTimer()
		delete(b.channels, ch)
		d.Unlock()
	}()
	disconnected := make(chan struct{})
	go func() {
		defer close(disconnected)
		for {
			if _, _, err := conn.ReadMessage(); err != nil {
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
	for len(snapshot) > 0 {
		n := min(len(snapshot), 65536)
		if send(snapshot[:n]) != nil {
			return
		}
		snapshot = snapshot[n:]
	}
	for {
		select {
		case <-disconnected:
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
			if send(buf) != nil {
				return
			}
		}
	}
}
