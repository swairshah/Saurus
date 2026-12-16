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

// Session-wide own/disown and detach include both placed and detached
// panes. Device and forwarding blocks have separate ownership rules.
func (b *Block) sessionOwnable() bool {
	return b.Creator == terminal || b.Creator == onboarding || b.plugin != nil
}

func (d *Server) claim(p *Peer, s *Session, args M, own bool) (any, error) {
	blocks := []*Block{}
	ids := list(args, "block_ids")
	if len(ids) == 0 {
		for _, b := range s.allBlocks() {
			if b.sessionOwnable() {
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
		if b.forward != nil {
			if b.forward.principal != p.principal() || (b.Owner != "" && b.Owner != p.ID) {
				return nil, fmt.Errorf("forward belongs to a different client")
			}
		} else if !b.sessionOwnable() && b.Creator != audio {
			return nil, fmt.Errorf("unknown block %q", key)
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

// Terminal viewers keep their claim while another desktop controls the PTY.
// An explicit take outranks every passive request. Within each group, prefer
// the newest claim, including renewed requests from an existing viewer.
func (b *Block) terminalClaim(id string, request bool) {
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
	if own && b.Creator == terminal {
		b.terminalClaim(p.ID, request)
	} else {
		b.clearClaim(p.ID)
	}
	if own {
		if request {
			reason = "request"
			if old == "" {
				b.Owner = p.ID
			} else if b.Creator != terminal && old != p.ID {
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
	if b.Owner == "" && b.Creator == terminal {
		b.Owner = d.nextViewer(b)
	} else if b.Owner == "" && len(b.waiters) > 0 {
		b.Owner = b.waiters[0]
		b.waiters = b.waiters[1:]
	}
	if b.Owner != old {
		if b.forward != nil {
			d.changeForwardOwner(b)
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
	if reason != "lost" || b.Creator != terminal {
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
		d.endPerform(p, q, nil, &requestError{"client_unavailable", "client disconnected", 503})
	}
	p.performing = nil
	for _, group := range p.uploads {
		group.discard()
	}
	p.uploads = nil
	d.releaseTransientBlocks(p)
	changes := ownershipChanges{}
	for _, b := range d.blocks {
		d.releaseOwnership(p, b, reason, changes)
	}
	changes.publish(d)
}

type terminalSizeRequest struct {
	cols, rows, width, height int
	updated                   time.Time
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
		size := terminalSizeRequest{cols: int(cols), rows: int(rows), updated: time.Now()}
		// The first drawable can report zero pixels. Until both metrics
		// arrive, retain the working cell dimensions on the server.
		w, h := num(args, "cell_width_px", 0), num(args, "cell_height_px", 0)
		if w > 0 && h > 0 && w <= 65535 && h <= 65535 && w == float64(int(w)) && h == float64(int(h)) {
			size.width, size.height = int(w), int(h)
		}
		requests[b] = size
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
	if err := b.resize(cols, rows); err != nil {
		return err
	}
	b.cellWidth, b.cellHeight = size.width, size.height
	if len(b.channels) > 0 {
		b.publishMetadata(b.resizeMetadata(), true)
	}
	payload := M{"session_id": b.Session, "block_id": b.ID, "creator_name": terminal, "columns": cols, "rows": rows, "cell_width_px": b.cellWidth, "cell_height_px": b.cellHeight, "owner": b.Owner}
	if p != nil {
		payload["principal"] = p.summary()["principal"]
	}
	d.event("terminal.size_changed", payload)
	return nil
}
func (d *Server) attachClient(peer *Peer, sid string) {
	if !peer.attached[sid] {
		peer.attach(sid)
		if s := d.session(sid); s != nil {
			s.viewers = append(s.viewers, peer.ID)
		}
		d.event("client_connected", M{"session_id": sid, "client_id": peer.ID, "principal": peer.summary()["principal"], "connected_at": peer.joined})
	}
}

func (d *Server) detachClient(peer *Peer, s *Session) {
	if !peer.attached[s.ID] {
		return
	}
	changes := ownershipChanges{}
	for _, b := range s.allBlocks() {
		if b.sessionOwnable() {
			d.releaseOwnership(peer, b, "disconnect", changes)
		}
	}
	changes.publish(d)
	delete(peer.attached, s.ID)
	s.viewers = remove(s.viewers, peer.ID)
	d.event("client_disconnected", M{"session_id": s.ID, "client_id": peer.ID, "principal": peer.identity()})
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
	var protocols []string
	for i, v := range requests {
		req, _ := v.(M)
		if str(req, "creator_name") == "" || str(req, "data_ref_id") == "" {
			return nil, badRequest(fmt.Sprintf("data_tickets[%d] requires a creator_name and data_ref_id", i))
		}
		if str(req, "creator_name") == terminal && str(req, "data_ref_id") == "terminal" {
			protocol := str(req, "subprotocol")
			if protocol != "" && protocol != dataProtocol {
				return nil, badRequest("unsupported data protocol")
			}
			if !slices.Contains(protocols, protocol) {
				protocols = append(protocols, protocol)
			}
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
		if len(protocols) > 0 {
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
	if count := len(panes) * len(protocols); count != 0 {
		if err := d.reserveTickets(count); err != nil {
			return nil, err
		}
		tickets := make([]M, 0, count)
		for _, b := range panes {
			for _, protocol := range protocols {
				t := d.newTicket(peer, b, nil)
				t["block_id"], t["session_id"], t["data_ref_id"] = b.ID, b.Session, "terminal"
				if protocol != "" {
					t["subprotocol"] = protocol
				}
				tickets = append(tickets, t)
			}
		}
		result["data_tickets"] = tickets
	}
	return result, nil
}
func (d *Server) complete(p M) M {
	entries := []M{}
	prefix := str(p, "prefix")
	for _, t := range d.targets("*", str(obj(p, "scope"), "session"), list(p, "kinds")) {
		key := first(t.Block, t.Window, t.Session)
		for form, v := range map[string]string{"id": key, "label": t.Label, "short_id": key[max(0, len(key)-6):]} {
			if v != "" && strings.HasPrefix(v, prefix) {
				entries = append(entries, M{"form": form, "target": t, "value": v})
			}
		}
	}
	return M{"completions": entries}
}
