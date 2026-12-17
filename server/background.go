package main

import "time"

// Cap deferred changes and explicit background echoes per pane. Larger
// bursts fall back to a snapshot when the user returns.
const backgroundOutputLimit = 8 << 10
const completionPreviewLimit = 256 << 10

type backgroundPane struct {
	session  string
	bytes    int
	paused   bool
	deferred *deferredOutput
	preview  string
}

// Only native subscriptions have direct access to the terminal on return.
// Sending small changes intact preserves scrollback and a partially parsed
// escape sequence. A resize, even one later reversed, invalidates the delta.
type deferredOutput struct {
	grid uint64
	data []byte
}

type backgroundPanes map[string]backgroundPane

// A tab doesn't need a viewer, scrollback or grid ownership for Close
// Other Tabs to know that a command has printed something since selection.
func (p *Peer) watchUnopened(selected string) {
	if !p.notifyPaused {
		selected = ""
	}
	if p.noticeSession != selected {
		p.noticeSession, p.reportedOutput = selected, nil
	}
	for bid := range p.watch {
		delete(p.reportedOutput, bid)
	}
}

func (p *Peer) noteUnwatchedOutput(b *Block) {
	if p.noticeSession == "" || p.noticeSession != b.Session || b.held ||
		b.Placement != "placed" || b.Creator != terminal || p.reportedOutput[b.ID] {
		return
	}
	if p.reportedOutput == nil {
		p.reportedOutput = make(map[string]bool)
	}
	p.reportedOutput[b.ID] = true
	p.send(encoded(M{"type": "saurus.background_output", "block_id": b.ID}))
}

func (next backgroundPanes) retain(previous backgroundPanes, selected, sid, bid string) {
	// Clients that explicitly watch a list without a selected session
	// expect continuous output for every entry.
	if selected == "" || sid == selected {
		return
	}
	p := previous[bid]
	if p.session != sid {
		p = backgroundPane{session: sid}
	}
	next[bid] = p
}

// The first write can already exceed the limit. In that case the desktop
// needs a single marker to tell an untouched tab from one with unseen output.
func (panes backgroundPanes) pause(bid string, n int) (paused, firstWrite bool) {
	p, ok := panes[bid]
	if !ok {
		return false, false
	}
	firstWrite = p.bytes == 0
	if !p.paused {
		p.bytes += n
		p.paused = p.bytes >= backgroundOutputLimit
		panes[bid] = p
	}
	return p.paused, firstWrite
}

func (p *Peer) deferOutput(bid string, data []byte) bool {
	paused, first := p.background.pause(bid, len(data))
	pane := p.background[bid]
	pending := pane.deferred
	if !paused && pending == nil {
		return false
	}
	if pending != nil {
		if pane.preview != "" && len(pending.data)+len(data) >= backgroundOutputLimit {
			// The job resumed. Discard the speculative screen and return to
			// ordinary replay on selection, even if an ack is in flight.
			p.send(encoded(M{"type": "saurus.preview_expired", "token": pane.preview}))
			pane.preview, pane.deferred = "", nil
			p.background[bid] = pane
		} else if paused && pane.preview == "" {
			pending.data = nil
		} else {
			// The PTY reader reuses its read buffer.
			pending.data = append(pending.data, data...)
		}
	}
	if first && p.notifyPaused {
		p.send(encoded(M{"type": "saurus.background_output", "block_id": bid}))
	}
	return true
}

// A completed job is likely to be selected just after its notification.
// Offer a bounded replacement screen without waking the parked renderer.
// Keep the pane paused until the viewer confirms it used that exact screen.
func (d *Server) previewCompletion(b *Block) {
	if b.held || !b.ghost.atGround() {
		return
	}
	now := time.Now()
	var packet []byte
	var token string
	for _, p := range d.peers {
		if !p.offerPreviews || p.watch[b.ID] != b || now.Before(p.nextPreview) || len(p.out) >= cap(p.out)/2 {
			continue
		}
		pane := p.background[b.ID]
		size := b.desired[p.ID]
		if !pane.paused || pane.session != b.Session || size.cols != b.Cols || size.rows != b.Rows {
			continue
		}
		// Throttle attempts as well as successful sends. A densely styled
		// screen can exceed the byte budget even with very little history.
		p.nextPreview = now.Add(time.Second)
		if packet == nil {
			history, _, _, valid := b.ghost.capturePosition()
			if !valid || history+b.Rows > maxCompletionRows {
				return
			}
			data := b.snapshot(size)
			if len(data) == 0 || len(data) > completionPreviewLimit {
				return
			}
			token = id("preview")
			packet = encoded(M{"type": "saurus.completion_preview", "session_id": b.Session,
				"block_id": b.ID, "token": token, "data": data})
		}
		// The prompt may arrive a few PTY reads after the status report.
		pane.preview = token
		pane.deferred = &deferredOutput{grid: b.gridVersion}
		p.background[b.ID] = pane
		p.send(packet)
	}
}

func (next backgroundPanes) watch(p *Peer, b *Block, selected string, reset, deferBackground bool, preview string) {
	hidden := selected != "" && selected != b.Session
	prior := p.background[b.ID]
	if hidden && !reset && prior.session == b.Session && (deferBackground || prior.deferred == nil) {
		// Keep the budget and any explicit echo across unrelated layout updates.
		next[b.ID] = prior
		return
	}
	if selected == b.Session && prior.session == b.Session && preview != "" && preview == prior.preview {
		// catchUp still requires a fresh screen after a resize or handoff.
		prior.paused = false
	}
	p.catchUp(b, prior, reset)
	if hidden {
		pane := backgroundPane{session: b.Session}
		if deferBackground {
			pane.deferred = &deferredOutput{grid: b.gridVersion}
		}
		next[b.ID] = pane
	}
}

func (p *Peer) catchUp(b *Block, prior backgroundPane, reset bool) {
	if reset || prior.paused || prior.deferred != nil && prior.deferred.grid != b.gridVersion {
		p.send(encoded(M{"type": "replay", "block_id": b.ID, "data": b.snapshot(b.desired[p.ID])}))
	} else if prior.deferred != nil && len(prior.deferred.data) > 0 {
		// Queries in this batch have already been answered while hidden.
		p.send(encoded(M{"type": "output", "block_id": b.ID, "data": prior.deferred.data, "deferred": true}))
	}
}

// A paste or scripted write aimed at a hidden pane needs its echo in the
// retained view. Resume only the writer's subscription, in output order.
func (p *Peer) followInput(b *Block, size int, err error) error {
	if err != nil || size == 0 || p == nil {
		return err
	}
	prior := p.background[b.ID]
	if prior.deferred != nil && !prior.paused && p.watch[b.ID] == b {
		p.catchUp(b, prior, false)
		prior.deferred = nil
		p.background[b.ID] = prior
	}
	return nil
}

// A watched pane can keep its grid and receive output without being
// allowed to send anything back. Let the server answer terminal queries
// whenever no desktop can respond. Older clients omit visible_blocks.
func (p *Peer) updateResponders(visible []any) {
	next := make(map[string]*Block)
	include := func(id string) {
		if b := p.watch[id]; b != nil && p.background[id].session == "" {
			next[id] = b
		}
	}
	if visible == nil {
		for id := range p.watch {
			include(id)
		}
	} else {
		for _, v := range visible {
			if id, ok := v.(string); ok {
				include(id)
			}
		}
	}
	for id, b := range p.responders {
		if next[id] != b {
			b.responders.Add(-1)
		}
	}
	for id, b := range next {
		if p.responders[id] != b {
			b.responders.Add(1)
		}
	}
	p.responders = next
}
