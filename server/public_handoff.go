package main

import "time"

// A visible pane already has a usable control path for input. Check whether
// its data stream needs replacing without blocking that path. Only the bridge
// loop updates streams and sizes, and reads next after run closes done.
type gridHandoff struct {
	old       *terminalStream
	clientID  string
	requestID any
	retiring  chan struct{}
	next      terminalOpen
}

func (h *gridHandoff) retired() bool {
	select {
	case <-h.retiring:
		return true
	default:
		return false
	}
}

func (h *gridHandoff) run(r *publicClient, done chan struct{}) {
	defer close(done)
	o := &h.next
	var batch controlBatch
	probe := func(method string) *controlQuery {
		return batch.add("block.method", M{"session_id": o.sid, "block_id": o.bid, "method": method, "args": M{}})
	}
	screen, current := probe("modes"), probe("size")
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
	// Retire the old reader before requesting a new ticket. Its queued
	// frames and close event must never reach the replacement snapshot.
	close(h.retiring)
	h.old.c.Close()
	if err := r.openGroup([]*terminalOpen{o}); err != nil {
		o.err = err
	}
}
