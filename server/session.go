package main

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
)

func (s *Session) detached(key string) *Block {
	for _, b := range s.Detached {
		if b.ID == key {
			return b
		}
	}
	return nil
}
func (s *Session) placedBlocks() []*Block {
	var blocks []*Block
	for _, w := range s.Windows {
		for _, l := range w.Layers {
			blocks = append(blocks, l.Blocks...)
		}
	}
	return blocks
}
func (s *Session) allBlocks() []*Block {
	return append(s.placedBlocks(), s.Detached...)
}

// A manual close of the last tab hides the whole session for Undo. Keep
// the session's tab tree and publish the same events as session.destroy.
func (d *Server) destroySession(s *Session, undo *undoHold) {
	sid := s.ID
	defer d.batchDesktopChanges()()
	if len(s.Windows) == 0 {
		undo = nil
	}
	d.clearUndo(func(u undoItem) bool { return u.session == s && (undo == nil || u.owner != undo.owner) })
	var closed []M
	if undo != nil {
		d.detachForUndo(s)
		d.remember(undoItem{session: s}, undo)
	} else {
		closed = d.dropSession(s)
	}
	d.Sessions = remove(d.Sessions, s)
	d.tidy()
	d.detachSession(sid)
	// A permanent close advances once per placed pane, with just one
	// final view event. Detached blocks only publish their close.
	if placed := len(closed) - len(s.Detached); placed > 0 {
		s.Revision += placed
		d.event("session_view_changed", M{"session_id": sid, "revision": s.Revision})
	}
	if undo == nil {
		s.Windows, s.Detached, s.Active = nil, nil, ""
	}
	for _, event := range closed {
		d.event("block_closed", event)
	}
	d.event("session_destroyed", M{"session_id": sid})
}

func (d *Server) dropSession(s *Session) []M {
	blocks := s.allBlocks()
	closed := make([]M, len(blocks))
	for i, b := range blocks {
		closed[i] = closedEvent(s.ID, b, "session")
		d.discard([]string{b.ID})
	}
	return closed
}
func (s *Session) detach(w *Window, b *Block) {
	l := w.layer(b.ID)
	l.Root = l.Root.cut(b.ID)
	if l.Root == nil {
		w.Layers = remove(w.Layers, l)
	}
	if len(w.Layers) == 0 {
		s.Windows = remove(s.Windows, w)
	}
	b.Window = ""
	b.Layer = ""
	b.Placement = "detached"
	s.Detached = append(s.Detached, b)
}

// A tab may include a forwarding endpoint or a file transfer alongside
// shells. A session-wide claim must respect each provider's principal.
func (b *Block) canClaim(p *Peer) bool {
	if !b.service() {
		return b.Creator == terminal || b.Creator == onboarding || b.plugin != nil
	}
	if b.servicePrincipal != p.principal() {
		return false
	}
	// A helper reconnecting by ID can reclaim an idle endpoint. A live
	// tunnel requires an attached viewer and an explicit handoff. The
	// session SSH agent is always private to the forwarding client.
	if b.forward != nil && b.Owner != "" && b.Owner != p.ID {
		return b.forward.agent == nil && p.attached[b.Session]
	}
	return true
}

func (b *Block) tracksClaims() bool {
	return b.Creator == terminal || b.service()
}

func (d *Server) claim(p *Peer, s *Session, args M, own bool) (any, error) {
	blocks := []*Block{}
	ids := list(args, "block_ids")
	if len(ids) == 0 {
		for _, b := range s.allBlocks() {
			if b.canClaim(p) {
				blocks = append(blocks, b)
			}
		}
	}
	seen := map[string]bool{}
	for _, v := range ids {
		key, _ := v.(string)
		if seen[key] {
			continue
		}
		seen[key] = true
		b := d.blocks[key]
		if b == nil || b.held || b.Session != s.ID {
			return nil, fmt.Errorf("unknown block %q", key)
		}
		if !b.canClaim(p) {
			return nil, fmt.Errorf("block belongs to a different client")
		}
		blocks = append(blocks, b)
	}
	result := []M{}
	changes := ownershipChanges{}
	for _, b := range blocks {
		d.setOwnership(p, b, own, str(args, "mode") == "request", changes)
		row := M{"block_id": b.ID}
		if b.Owner != "" {
			row["owner"] = b.Owner
		}
		result = append(result, row)
	}
	changes.publish(d)
	return M{"blocks": result}, nil
}

// Multiple panes may change hands together. Observers see all the owner
// transitions, then a single revision for each affected visible layout.
type ownershipChanges map[string]bool

func (changes ownershipChanges) publish(d *Server) {
	for sid := range changes {
		if d.session(sid) != nil {
			d.event("session_view_changed", M{"session_id": sid})
		}
	}
}

// Viewers retain their place while another desktop controls the block.
// An explicit take outranks every passive request. Within each group, prefer
// the newest claim, including renewed requests from an existing viewer.
func (b *Block) registerClaim(id string, request bool) {
	if request && slices.Contains(b.takers, id) {
		return
	}
	b.clearClaim(id)
	if request {
		b.waiters = append(b.waiters, id)
	} else {
		b.takers = append(b.takers, id)
	}
}

func (b *Block) clearClaim(id string) {
	b.waiters = remove(b.waiters, id)
	b.takers = remove(b.takers, id)
}

func (b *Block) hasClaim(id string) bool {
	return slices.Contains(b.waiters, id) || slices.Contains(b.takers, id)
}

func (d *Server) nextViewer(b *Block) string {
	for _, group := range [][]string{b.takers, b.waiters} {
		for _, id := range slices.Backward(group) {
			if d.lost[id] == nil {
				return id
			}
		}
	}
	return ""
}

func (d *Server) setOwnership(p *Peer, b *Block, own, request bool, changes ownershipChanges) {
	old := b.Owner
	reason := "disown"
	if own && b.tracksClaims() {
		b.registerClaim(p.ID, request)
	} else {
		b.clearClaim(p.ID)
	}
	if own {
		if request {
			reason = "request"
			if old == "" {
				b.Owner = p.ID
			} else if !b.tracksClaims() && old != p.ID {
				b.waiters = append(b.waiters, p.ID)
			}
		} else {
			reason = "take"
			b.Owner = p.ID
		}
	} else if old == p.ID {
		b.Owner = ""
	}
	if own && b.Owner == p.ID && (old != p.ID || !request) {
		b.claimEpoch++
	}
	d.reassign(b, old, reason, changes)
}

func (d *Server) reassign(b *Block, old, reason string, changes ownershipChanges) {
	if b.Owner == "" && b.tracksClaims() {
		b.Owner = d.nextViewer(b)
	} else if b.Owner == "" && len(b.waiters) > 0 {
		b.Owner = b.waiters[0]
		b.waiters = b.waiters[1:]
	}
	if b.Owner != old {
		if b.forward != nil {
			d.changeForwardOwner(b)
		}
		if b.Creator == files {
			for key, t := range d.tickets {
				if t.block == b {
					delete(d.tickets, key)
				}
			}
		}
		if b.Creator == audio {
			// A ticket issued before a handoff must not reconnect the old owner.
			for id, t := range d.tickets {
				if t.block == b && t.ref == "audio" {
					delete(d.tickets, id)
				}
			}
			if b.audio != nil && b.audio.client != nil {
				b.endAudio()
			}
			d.audioChanged(b)
		}
		if dims, ok := b.desired[b.Owner]; ok {
			d.resizeTerminal(b, dims, d.peers[b.Owner])
		}
		if t := b.themes[b.Owner]; t != nil {
			b.applyTheme(t)
		}
		data := M{"session_id": b.Session, "block_id": b.ID, "reason": reason}
		if old != "" {
			data["previous"] = old
		}
		if b.Owner != "" {
			data["owner"] = b.Owner
		}
		if b.Placement == "placed" {
			changes[b.Session] = true
		}
		d.event("block_owner_changed", data)
	}
}

func (d *Server) releaseOwnership(p *Peer, b *Block, reason string, changes ownershipChanges) {
	if reason != "lost" {
		delete(b.desired, p.ID)
		delete(b.themes, p.ID)
	}
	if reason != "lost" || !b.tracksClaims() {
		b.clearClaim(p.ID)
	}
	if b.Owner != p.ID {
		return
	}
	b.Owner = ""
	d.reassign(b, p.ID, reason, changes)
}

func (d *Server) releasePeer(p *Peer) {
	reason := "lost"
	if d.lost[p.ID] == nil {
		reason = "disconnect"
		d.clearUndo(func(u undoItem) bool { return u.owner == p.ID })
	}
	d.dropPrompt(p, promptResult{reason: "no_client"})
	for _, q := range p.performing {
		message := fmt.Sprintf("%q lost its connection before it answered", p.actionLabel())
		if q.id == "" {
			message = fmt.Sprintf("cannot ask %q to perform %q: the connection is not receiving events", p.actionLabel(), str(q.payload, "action"))
		}
		d.endPerform(p, q, nil, &requestError{"client_unavailable", message, 409})
	}
	p.performing = nil
	for _, group := range p.uploads {
		group.discard()
	}
	p.uploads = nil
	d.releaseTransientBlocks(p)
	changes := ownershipChanges{}
	for _, b := range d.blocks {
		if reason == "disconnect" {
			b.finishStreams(p.ID)
		}
		d.releaseOwnership(p, b, reason, changes)
	}
	changes.publish(d)
}

type terminalSizeRequest struct {
	cols, rows, width, height int
	updated                   time.Time
}

// A first desktop measurement can have zero pixels. Until both metrics
// arrive, preserve the server's working cell dimensions.
func measuredGrid(args M, cols, rows int) terminalSizeRequest {
	size := terminalSizeRequest{cols: cols, rows: rows, updated: time.Now()}
	w, h := num(args, "cell_width_px", 0), num(args, "cell_height_px", 0)
	if w > 0 && h > 0 && w <= 65535 && h <= 65535 && w == float64(int(w)) && h == float64(int(h)) {
		size.width, size.height = int(w), int(h)
	}
	return size
}

func (d *Server) requestGrid(peer *Peer, b *Block, size terminalSizeRequest) error {
	// Remember a spectator's size without disturbing the current owner.
	if b.Owner == "" || b.Owner == peer.ID {
		if err := d.resizeTerminal(b, size, peer); err != nil {
			return err
		}
	}
	b.desired[peer.ID] = size
	return nil
}

func (d *Server) measureWatchedPanes(peer *Peer, p M) error {
	sizes := obj(p, "sizes")
	if len(sizes) == 0 {
		return nil
	}
	// Validate the entire split before changing a grid. A closing pane may
	// already be gone, and an unrelated ID must never resize another PTY.
	requests := map[*Block]terminalSizeRequest{}
	for _, id := range list(p, "blocks") {
		key, _ := id.(string)
		b := d.blocks[key]
		if b == nil || b.held || b.Creator != terminal || sizes[key] == nil {
			continue
		}
		args := obj(sizes, key)
		cols, rows := num(args, "cols", num(args, "columns", 0)), num(args, "rows", 0)
		if cols < 1 || cols > 1024 || rows < 1 || rows > 512 || cols != float64(int(cols)) || rows != float64(int(rows)) {
			return badRequest("invalid terminal size")
		}
		requests[b] = measuredGrid(args, int(cols), int(rows))
	}
	for b, size := range requests {
		if err := d.requestGrid(peer, b, size); err != nil {
			return err
		}
	}
	return nil
}

func (d *Server) resizeTerminal(b *Block, size terminalSizeRequest, p *Peer) error {
	cols, rows := size.cols, size.rows
	if size.width <= 0 {
		size.width = b.cellWidth
	}
	if size.height <= 0 {
		size.height = b.cellHeight
	}
	if b.Cols == cols && b.Rows == rows && b.cellWidth == size.width && b.cellHeight == size.height {
		return nil
	}
	if err := b.resize(cols, rows, size.width, size.height); err != nil {
		return err
	}
	if len(b.channels) > 0 {
		b.publishMetadata(b.resizeMetadata(), true)
	}
	payload := M{"session_id": b.Session, "block_id": b.ID, "creator_name": terminal, "columns": cols, "rows": rows, "cell_width_px": b.cellWidth, "cell_height_px": b.cellHeight, "owner": b.Owner}
	if p != nil {
		payload["principal"] = p.identity()
	}
	d.event("terminal.size_changed", payload)
	return nil
}
func (d *Server) sessionCreated(s *Session) {
	d.event("session_created", M{"session_id": s.ID, "label": s.Label})
	for _, peer := range d.peers {
		if peer.gui {
			d.joinSession(peer, s.ID, true)
		}
	}
}

// A session has one participant per client even if it is both visible
// in the native sidebar and explicitly attached through the public API.
func (d *Server) joinSession(peer *Peer, sid string, desktop bool) {
	if peer.memberships == nil {
		peer.memberships = make(map[string]sessionPresence)
	}
	entry, present := peer.memberships[sid]
	if !present {
		entry.since = time.Now().UTC()
	}
	entry.desktop = entry.desktop || desktop
	peer.memberships[sid] = entry
	if !present {
		d.event("client_connected", M{"session_id": sid, "client_id": peer.ID, "principal": peer.clientPrincipal(), "connected_at": entry.since})
	}
}

func (d *Server) leaveSession(peer *Peer, sid string) {
	if _, present := peer.memberships[sid]; present {
		delete(peer.memberships, sid)
		d.event("client_disconnected", M{"session_id": sid, "client_id": peer.ID, "principal": peer.clientPrincipal()})
	}
}

func (d *Server) detachSession(sid string) {
	for _, peer := range d.peers {
		d.leaveSession(peer, sid)
		delete(peer.attached, sid)
	}
	d.detachLostClients(sid)
}

func (d *Server) attachClient(peer *Peer, sid string) {
	if !peer.attached[sid] {
		peer.attach(sid)
		if s := d.session(sid); s != nil {
			s.viewers = append(s.viewers, peer.ID)
		}
		d.joinSession(peer, sid, false)
	}
}

func (d *Server) detachClient(peer *Peer, s *Session) {
	if !peer.attached[s.ID] {
		return
	}
	changes := ownershipChanges{}
	for _, b := range s.allBlocks() {
		b.finishStreams(peer.ID)
		d.releaseOwnership(peer, b, "disconnect", changes)
	}
	changes.publish(d)
	delete(peer.attached, s.ID)
	s.viewers = remove(s.viewers, peer.ID)
	if !peer.memberships[s.ID].desktop {
		d.leaveSession(peer, s.ID)
	}
}

// Closing a whole session detaches each viewer in turn. Those handoffs
// determine the last real PTY size kept for Undo, even with no owner left.
func (d *Server) detachForUndo(s *Session) {
	for _, id := range slices.Clone(s.viewers) {
		if peer := d.peers[id]; peer != nil {
			d.detachClient(peer, s)
		}
	}
	s.viewers = nil
	// Lost clients and previously closed windows can still have preferences
	// even though they didn't participate in the live detach sequence.
	for _, b := range d.blocks {
		if b.Session == s.ID {
			clear(b.desired)
			clear(b.themes)
		}
	}
}

func (d *Server) bootstrap(peer *Peer, p M) (any, error) {
	requests := list(p, "data_tickets")
	if len(requests) > 8 {
		return nil, badRequest("too many data ticket requests")
	}
	var references []dataReference
	for i, v := range requests {
		req, _ := v.(M)
		if str(req, "creator_name") == "" {
			return nil, badRequest(fmt.Sprintf("data_tickets[%d] requires a creator_name", i))
		}
		ref, err := parseDataReference(req)
		if err != nil {
			return nil, badRequest(fmt.Sprintf("session.bootstrap request: data_tickets[%d]: %s", i, err))
		}
		if str(req, "creator_name") == terminal && !slices.Contains(references, ref) {
			references = append(references, ref)
		}
	}
	// Omitted and null select a single session. An explicit list, even
	// an empty one, requests only those attachments and no selection.
	ids, specified := p["attach_session_ids"].([]any)
	if p["attach_session_ids"] != nil && !specified {
		return nil, badRequest("expected an array of session IDs")
	}
	validID := func(id string) bool {
		key, ok := strings.CutPrefix(id, "session:")
		return ok && uuid.Validate(key) == nil
	}
	preferred := str(p, "preferred_session_id")
	if preferred != "" && !validID(preferred) {
		return nil, badRequest("invalid preferred session ID")
	}
	for _, v := range ids {
		id, _ := v.(string)
		if !validID(id) {
			return nil, badRequest("invalid session ID in attach_session_ids")
		}
	}
	if !specified {
		if d.session(preferred) == nil && len(d.Sessions) > 0 {
			preferred = d.Sessions[0].ID
		}
		ids = []any{preferred}
	}
	attach, err := d.request(peer, "session.attach_all", M{"event_scope": p["event_scope"]})
	if err != nil {
		return nil, err
	}
	status, err := d.request(peer, "server.status", M{})
	if err != nil {
		return nil, err
	}
	result := M{"attach_all": attach, "server_status": status, "client_id": peer.ID, "selected_session": nil}
	attached := []M{}
	var panes []*Block
	seen := map[string]bool{}
	for _, id := range ids {
		key, _ := id.(string)
		s := d.session(key)
		if s == nil || s.ID != key || seen[key] {
			continue
		}
		seen[key] = true
		d.attachClient(peer, s.ID)
		entry := M{"session": M{"session_id": s.ID, "label": s.Label}, "view": d.view(s)}
		if specified {
			attached = append(attached, entry)
		} else {
			result["selected_session"] = entry
		}
		// A reconnecting desktop can restore a different tab than the
		// server's active one. Follow the complete view in layout order,
		// including minimized and zoom-hidden panes, excluding detached jobs.
		if len(references) > 0 {
			for _, b := range s.placedBlocks() {
				if b.Creator == terminal {
					panes = append(panes, b)
				}
			}
		}
	}
	if len(attached) > 0 {
		result["attached_sessions"] = attached
	}
	if count := len(panes) * len(references); count != 0 {
		if err := d.reserveTickets(count); err != nil {
			return nil, err
		}
		tickets := make([]M, 0, count)
		for _, b := range panes {
			for _, ref := range references {
				t := d.terminalTicket(peer, b, ref)
				t["block_id"], t["session_id"], t["data_ref_id"] = b.ID, b.Session, ref.name
				if ref.protocol != "" {
					t["subprotocol"] = ref.protocol
				}
				tickets = append(tickets, t)
			}
		}
		result["data_tickets"] = tickets
	}
	return result, nil
}
