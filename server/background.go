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

func (panes backgroundPanes) pause(bid string, n int) bool {
	p, ok := panes[bid]
	if !ok {
		return false
	}
	if !p.paused() {
		p.bytes += n
		panes[bid] = p
	}
	return p.paused()
}
