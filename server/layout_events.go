package main

import "slices"

// A layout edit has several public notifications, but the desktop needs just
// one snapshot. Publish that snapshot with the final view revision.
func (d *Server) createdBlocks(s *Session, peer *Peer, ids []string, detached bool) {
	for _, id := range ids {
		b := d.blocks[id]
		claim := (b.Creator == terminal || b.Creator == onboarding || b.service()) && peer.attached[s.ID]
		if b.service() && detached {
			// Native helpers can create an owned service without a public attachment.
			claim = true
		}
		if claim {
			b.Owner = peer.ID
			if b.forward != nil {
				b.forward.lastOwner = peer.ID
			}
			if b.tracksClaims() {
				b.takers = []string{peer.ID}
			}
		}
		d.publish("block_created", M{"session_id": s.ID, "block_id": id, "creator_name": b.Creator, "flavor": b.Flavor, "label": b.Label}, !detached)
		if claim {
			d.publish("block_owner_changed", M{"session_id": s.ID, "block_id": id, "owner": peer.ID, "reason": "create"}, true)
		}
	}
}

func (d *Server) layoutChanged(s *Session, previous string) {
	if previous != s.Active {
		d.publish("active_window_changed", M{"session_id": s.ID, "window_id": s.Active}, true)
	}
	// The native app can remove the session with the last window. Deliver
	// that final revision to observers which still hold the old view.
	if d.session(s.ID) == nil {
		s.Revision++
	}
	d.event("session_view_changed", M{"session_id": s.ID, "revision": s.Revision})
}

// Capture the public block descriptions before discarding any of the PTYs.
// Undo holds publish their close only on expiration.
func (d *Server) closingBlocks(s *Session, ids []string, undo *undoHold) []M {
	if undo != nil {
		return nil
	}
	closed := make([]M, 0, len(ids))
	for _, id := range ids {
		closed = append(closed, closedEvent(s.ID, d.blocks[id], "request"))
	}
	return closed
}

func (d *Server) afterClose(s *Session, w *Window, previous string, closed []M) {
	d.tidy()
	if !slices.Contains(s.Windows, w) {
		d.publish("window_closed", M{"session_id": s.ID, "window_id": w.ID}, true)
	}
	d.layoutChanged(s, previous)
	for _, event := range closed {
		d.publish("block_closed", event, true)
	}
}
