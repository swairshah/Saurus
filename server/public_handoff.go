package main

import "time"

// A visible pane already has a usable control path for input. Check whether
// its data stream needs replacing without blocking that path. Only the bridge
// loop updates streams and sizes, and reads next after run closes done.
type gridHandoff struct {
	old       *terminalStream
	size      terminalSizeRequest
	clientID  string
	requestID any
	retiring  chan struct{}
	next      terminalOpen
	probed    *gridCandidate
	probedAt  time.Time
	reconnect bool
}

// A take on an unchanged grid need not send any resize marker. Require
// agreement between the live display, our latest request and the server.
// A stale local measurement or a missed marker still needs a full replay.
func (h *gridHandoff) aligned(current M) bool {
	if !h.old.aligned.Load() || h.size.cols != h.old.size.cols || h.size.rows != h.old.size.rows {
		return false
	}
	matches := func(grid M) bool {
		return num(grid, "columns", 0) == float64(h.size.cols) && num(grid, "rows", 0) == float64(h.size.rows)
	}
	return matches(current) && matches(findRow(current, "desired", "client_id", h.clientID))
}

func (h *gridHandoff) retired() bool {
	select {
	case <-h.retiring:
		return true
	default:
		return false
	}
}

func (batch *controlBatch) probeGrid(sid, bid string) (*controlQuery, *controlQuery) {
	probe := func(method string) *controlQuery {
		return batch.add("block.method", M{"session_id": sid, "block_id": bid, "method": method, "args": M{}})
	}
	return probe("modes"), probe("size")
}

// Only an activation already queued when the display opened can use the
// snapshot's owner. Later switches need a fresh probe even on the same grid.
func (h *gridHandoff) ownsRestoredGrid() bool {
	s := h.old
	if s.initialGrid == nil || s.gridChecked {
		return false
	}
	s.gridChecked = true
	if s.size != h.size || s.clientID != h.clientID || h.clientID == "" {
		return false
	}
	select {
	case owned := <-s.initialGrid:
		return owned
	case <-time.After(16 * time.Millisecond):
		// A large snapshot or an older peer may have no marker ready.
		return false
	}
}

func (h *gridHandoff) run(r *publicClient, done chan struct{}) {
	defer close(done)
	if h.reconnect {
		h.replace(r)
		return
	}
	if h.ownsRestoredGrid() {
		return
	}
	o := &h.next
	source := h.old.candidate.Load()
	unchanged := false
	if source == nil || source != h.probed || time.Since(h.probedAt) > 250*time.Millisecond {
		var batch controlBatch
		screen, current := batch.probeGrid(o.sid, o.bid)
		if err := r.exchange(batch, 12*time.Second); err != nil {
			o.err = err
			return
		}
		// Shell scrollback reflows. A full-screen program sends sparse patches,
		// scroll margins and mouse coordinates relative to one exact grid.
		if screen.err != nil || str(screen.result, "screen") != "alternate" ||
			current.err != nil || str(current.result, "owner") == h.clientID {
			return
		}
		// An explicit tab selection can apply its resize on the data
		// channel while this probe still describes the previous owner.
		// Keep that marker's result if it just aligned this exact grid.
		// A later resize, owner or failed replay still requires validation.
		if latest := h.old.candidate.Load(); latest != nil || !h.old.aligned.Load() || h.old.size != h.size {
			source = latest
		}
		if source != nil && source.owner != str(current.result, "owner") {
			source = nil
		}
		unchanged = source == nil && h.aligned(current.result)
	}
	if source != nil || unchanged {
		var claims controlBatch
		claim := o.own(&claims, "take")
		if err := r.exchange(claims, 12*time.Second); err != nil {
			o.err = err
			return
		}
		if claim.err != nil {
			o.err = claim.err
			return
		}
		if unchanged {
			if h.old.aligned.Load() {
				return
			}
			// A concurrent resize invalidated the original display.
			o.mode = ""
			h.replace(r)
			return
		}
		select {
		case applied := <-source.applied:
			if applied {
				return
			}
		case <-r.closed:
			o.err = r.readError
			return
		case <-time.After(250 * time.Millisecond):
		}
		// The peer did not send a usable resize marker. Fetch a fresh
		// snapshot without repeating the successful ownership request.
		o.mode = ""
	}
	h.replace(r)
}

func (h *gridHandoff) replace(r *publicClient) {
	o := &h.next
	// Retire the old reader before requesting a new ticket. Its queued
	// frames and close event must never reach the replacement snapshot.
	close(h.retiring)
	h.old.close()
	if err := r.openGroup([]*terminalOpen{o}); err != nil {
		o.err = err
	}
}
