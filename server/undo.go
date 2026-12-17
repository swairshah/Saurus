package main

import (
	"slices"
	"time"
)

// The boolean close option predates configurable durations.
const legacyUndoSeconds = 60

// Only a long-lived connection can undo its closes. The native app subscribes
// to all sessions. The public API explicitly attaches to individual sessions.
type undoHold struct {
	owner   string
	seconds int
}

func undoRequest(peer *Peer, sid string, p M) (*undoHold, error) {
	if raw, ok := p["undoable_for_secs"]; ok {
		n, valid := raw.(float64)
		if !valid || n != float64(int64(n)) {
			return nil, badRequest("undoable_for_secs must be an integer")
		}
		if n <= 0 || (!peer.gui && !peer.attached[sid]) {
			return nil, nil
		}
		return &undoHold{peer.ID, int(min(n, 600))}, nil
	}
	if flag(p, "undoable", flag(p, "undo", false)) {
		return &undoHold{peer.ID, legacyUndoSeconds}, nil
	}
	return nil, nil
}
func (u undoItem) keys() []string {
	if u.block != "" {
		return []string{u.block}
	}
	if u.window != nil {
		return u.window.keys()
	}
	var ids []string
	for _, b := range u.session.allBlocks() {
		ids = append(ids, b.ID)
	}
	return ids
}
func (d *Server) remember(item undoItem, hold *undoHold) {
	item.owner = hold.owner
	item.sessionIndex = slices.Index(d.Sessions, item.session)
	// A hidden PTY keeps running. End all active streams and invalidate
	// transfers. Unused display tickets check the live placement on redemption.
	for _, id := range item.keys() {
		b := d.blocks[id]
		if b == nil {
			continue
		}
		b.held = true
		b.endAudio()
		if b.forward != nil {
			b.forward.release()
		}
		b.Owner = ""
		b.waiters = nil
		b.takers = nil
		for _, peer := range d.peers {
			delete(peer.reportedOutput, id)
			if peer.watch[id] != nil {
				delete(peer.watch, id)
				delete(peer.background, id)
				if peer.responders[id] != nil {
					delete(peer.responders, id)
					b.responders.Add(-1)
				}
			}
		}
		for key, t := range d.tickets {
			if t.block == b {
				delete(d.tickets, key)
			}
		}
		b.finishStreams("")
	}
	token := id("undo")
	item.token = token
	item.timer = time.AfterFunc(time.Duration(hold.seconds)*time.Second, func() {
		d.Lock()
		defer d.Unlock()
		if d.stopping {
			return
		}
		d.clearUndo(func(u undoItem) bool { return u.token == token })
	})
	d.undo = append(d.undo, item)
}

// Free hidden children exactly once. An expired session also releases its
// earlier closes, so an older child cannot resurrect a discarded parent.
func (d *Server) clearUndo(match func(undoItem) bool) {
	parents := map[*Session]bool{}
	for _, u := range d.undo {
		if match(u) && u.window == nil {
			parents[u.session] = true
		}
	}
	d.undo = slices.DeleteFunc(d.undo, func(u undoItem) bool {
		if !parents[u.session] && !match(u) {
			return false
		}
		u.timer.Stop()
		live := d.session(u.session.ID) != nil
		for _, key := range u.keys() {
			if b := d.blocks[key]; b != nil && b.held {
				d.discard([]string{key})
				if live && u.window != nil {
					d.event("block_closed", closedEvent(u.session.ID, b, "request"))
				}
			}
		}
		return true
	})
}

func (d *Server) takeUndo(peer *Peer) (undoItem, error) {
	for i := len(d.undo) - 1; i >= 0; i-- {
		u := d.undo[i]
		if u.owner != peer.ID {
			continue
		}
		u.timer.Stop()
		d.undo = slices.Delete(d.undo, i, i+1)
		for _, id := range u.keys() {
			if b := d.blocks[id]; b != nil {
				b.held = false
			}
		}
		return u, nil
	}
	return undoItem{}, &requestError{"not_found", "nothing to undo", 404}
}
