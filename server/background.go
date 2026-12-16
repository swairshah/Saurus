package main

// Keep brief prompt changes ready for an immediate return. After a pane
// produces a screenful or so of output in another session, keep its grid
// claim but replace the data stream with a new snapshot on the next visit.
// Counts survive repeat watches (e.g. mounting another visible split).
const backgroundOutputLimit = 8 << 10

type backgroundPane struct {
	session string
	bytes   int
}

type backgroundPanes map[string]backgroundPane

func (p backgroundPane) paused() bool { return p.bytes >= backgroundOutputLimit }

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
	if !p.paused() {
		p.bytes += n
		panes[bid] = p
	}
	return p.paused(), firstWrite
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
