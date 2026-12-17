package main

import (
	"encoding/json"
	"io"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// When the Mac opens a session, read the other terminals without claiming
// their grids or sending input. Keep the snapshot in its native format until
// AppKit measures the destination. Limit both concurrent opens and memory.
const maxPrefetchedPanes = 64
const maxPreviewBytes = 80 << 20
const startupLifetime = 3 * time.Second
const prefetchPrefix = "desktop:prefetch:"
const maxCompletionRows = 4096
const previewProbeLimit = 48 << 10

// The bootstrap includes the other tabs, too. Keep one bounded batch until
// the Mac actually asks to read ahead for this session. The live view at
// that point determines which panes can use a ticket.
type startupTickets struct {
	sid     string
	expires time.Time
	panes   map[string]*controlQuery
}

func (d *publicDesktop) rememberStartupTabs(sid string, reply M) {
	panes := make(map[string]*controlQuery)
	for _, row := range asMaps(reply, "data_tickets") {
		bid := str(row, "block_id")
		if d.previews[bid] != nil || d.streams[bid] != nil ||
			num(row, "expires_in_ms", 0) <= float64(startupLifetime.Milliseconds()) {
			continue
		}
		if ticket := terminalTicketRow(row, sid, bid); ticket != nil {
			panes[bid] = ticket
			if len(panes) >= maxPrefetchedPanes {
				break
			}
		}
	}
	d.startupTabs = startupTickets{sid: sid, expires: time.Now().Add(startupLifetime), panes: panes}
}

func (d *publicDesktop) takeStartupTabs(sid string) map[string]*controlQuery {
	batch := d.startupTabs
	d.startupTabs = startupTickets{}
	if sid != batch.sid || !time.Now().Before(batch.expires) {
		return nil
	}
	return batch.panes
}

type prefetchedPane struct {
	sid, bid, request string
	stop              chan struct{}
	resume            bool
	startup           *controlQuery
	history, ticket   string
	inputSize         terminalSizeRequest
	waitingInput      bool

	// The socket reader and the desktop loop meet once, when a pane is
	// selected. Each byte goes into either the initial replay or live output.
	mu            sync.Mutex
	dial          *terminalDial
	claim         chan *terminalStream
	stream        *terminalStream
	frame, output []byte
	budget        *atomic.Int64
	reserved      int64
	cache         replayCache
	cols, rows    int
	live, closed  bool
}

// A session with many quiet shells can keep their streams open without
// multiplying the memory limit for large scrollbacks. Count backing arrays
// until a preview is discarded or handed off to a real terminal view.
// The pane lock protects reserved. Each socket has its own reader.
func (p *prefetchedPane) reserve(bytes int) bool {
	if p.budget == nil || bytes == 0 {
		return true
	}
	n := int64(bytes)
	for {
		used := p.budget.Load()
		if used+n > maxPreviewBytes {
			return false
		}
		if p.budget.CompareAndSwap(used, used+n) {
			p.reserved += n
			return true
		}
	}
}

func (p *prefetchedPane) releaseBuffers() {
	p.frame, p.output = nil, nil
	if p.reserved != 0 {
		p.budget.Add(-p.reserved)
		p.reserved = 0
	}
}

func (p *prefetchedPane) ready() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.frame != nil && !p.closed
}

// A complete native snapshot contains the active screen and current modes.
// Do not probe the network again while AppKit measures a matching tab.
func (d *publicDesktop) hasPreview(sid, bid string) bool {
	p := d.previews[bid]
	return p != nil && p.sid == sid && p.ready()
}

func (p *prefetchedPane) close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closeLocked()
}

// A restored window can be hidden or superseded before AppKit measures
// any panes. Release its speculative sockets even if no watch arrives.
func (p *prefetchedPane) expireStartup() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.live && p.claim == nil {
		p.closeLocked()
	}
}

func (p *prefetchedPane) closeLocked() {
	if !p.closed {
		p.closed = true
		close(p.stop)
		if p.claim != nil {
			close(p.claim)
		}
		p.releaseBuffers()
		if p.dial != nil {
			p.dial.cancel()
		}
		if p.stream != nil {
			p.stream.close()
		}
	}
}

// Selection can arrive between the ticket request and the first byte of
// the snapshot. Transfer the upgrade if the ticket is still outstanding,
// or let the greeting finish and give the sole reader to the mount worker.
func (p *prefetchedPane) takeOpening(o *terminalOpen) <-chan *terminalStream {
	p.mu.Lock()
	defer p.mu.Unlock()
	// A read-ahead pane may still be queued for a dial slot. There is
	// no in-flight connection to transfer until its reader starts.
	if p.closed || p.stream != nil || (p.startup != nil && p.dial == nil) {
		return nil
	}
	if p.request != "" || p.history != "" {
		o.dial, p.dial = p.dial, nil
		return nil
	}
	p.claim = make(chan *terminalStream, 1)
	return p.claim
}

func (p *prefetchedPane) capture(frame []byte) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return io.ErrClosedPipe
	}
	// Even without space for a replay, keep listening until the first
	// write so the app can warn before closing a tab with fresh output.
	if cap(frame) <= maxReplayFrame && p.reserve(cap(frame)) {
		p.frame = frame
	}
	return nil
}

func (p *prefetchedPane) feed(data []byte, metadata bool, emit func(bool, []byte) error) error {
	p.mu.Lock()
	if p.live {
		p.mu.Unlock()
		return p.cache.feed(data, metadata, emit)
	}
	defer p.mu.Unlock()
	if p.closed {
		return io.ErrClosedPipe
	}
	if metadata {
		var m struct {
			Type       string
			Cols, Rows int
		}
		if json.Unmarshal(data, &m) != nil {
			p.frame = nil
			return io.ErrUnexpectedEOF
		}
		if m.Type == "resize" {
			// Output on two different grids cannot be concatenated.
			if m.Cols < 1 || m.Rows < 1 || p.cols != 0 && (p.cols != m.Cols || p.rows != m.Rows) {
				p.frame = nil
				return io.ErrUnexpectedEOF
			}
			p.cols, p.rows = m.Cols, m.Rows
		}
		return nil
	}
	limit := maxReplayOutput
	if p.resume {
		limit = backgroundOutputLimit
	}
	if p.frame == nil || len(data) > limit-len(p.output) {
		p.frame = nil
		return io.ErrShortBuffer
	}
	next := append(p.output, data...)
	if !p.reserve(cap(next) - cap(p.output)) {
		p.frame = nil
		return io.ErrShortBuffer
	}
	p.output = next
	return nil
}

func (p *prefetchedPane) activate(size terminalSizeRequest, clientID string) (*terminalStream, []byte, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.frame == nil || size.cols < 2 || size.rows < 2 {
		return nil, nil, false
	}
	if p.resume && p.cols != 0 && (p.cols != size.cols || p.rows != size.rows) {
		return nil, nil, false
	}
	replay, alternate := decodeReplay(p.frame, p.output, size, true)
	if len(replay) == 0 {
		return nil, nil, alternate
	}
	// Hand the original frame, its preselection output and the last marker
	// to the live reader together. There is no second greeting on promotion.
	s := p.stream
	s.size, s.clientID = size, clientID
	p.cache = replayCache{stream: s, shared: alternate}
	if p.cols == size.cols && p.rows == size.rows {
		s.aligned.Store(true)
		if alternate && cap(p.frame) <= maxSharedFrame && len(p.output) <= maxSharedOutput {
			p.cache.start(p.frame)
			p.cache.cols, p.cache.rows, p.cache.output = p.cols, p.rows, p.output
		}
	} else if p.cols == 0 && len(p.output) == 0 {
		// Activation can race the first marker on the same socket.
		p.cache.start(p.frame)
	}
	p.live = true
	p.releaseBuffers()
	return p.stream, replay, alternate
}

// Record a new completion during the metadata refresh. The desktop loop
// checks whether output paused once the refresh has finished. Never fetch a
// whole set of already-finished terminals on initial attach or reconnect.
func (d *publicDesktop) noteCompletion(bid string, details M) {
	prior := d.details[bid]
	before, after := str(prior, "state"), str(details, "state")
	started := str(details, "work_started")
	if prior == nil || flag(prior, "metadata_pending", false) {
		return
	}
	// With a work marker the same turn can go from done to cleared.
	// Otherwise only transitions in the visible status are meaningful.
	if started != "" {
		if started == str(prior, "work_started") {
			return
		}
	} else if before == after {
		return
	}
	if started != "" || after == "done" || after == "idle" && (before == "working" || before == "running") {
		d.completedPane = bid
		d.completedAt = time.Now()
	} else if bid == d.completedPane {
		d.completedPane = ""
	}
}

// Keep at most one finished background job ready for the user to visit
// after the chime. A moved, evicted or active pane follows normal mounting.
func (d *publicDesktop) completedSession(selected string) string {
	bid := d.completedPane
	parked, size := d.background[bid], d.sizes[bid]
	if selected == "" || parked.session == "" || parked.session == selected ||
		size.cols < 2 || size.rows < 2 || windowFor(d.views[parked.session], bid) == nil {
		d.completedPane = ""
		return ""
	}
	if !parked.paused || d.previews[bid] == nil && time.Since(d.completedAt) > 2*time.Second {
		return ""
	}
	return parked.session
}

func (d *publicDesktop) previewTargets(sid string) map[string]string {
	wanted := map[string]string{}
	if sid != "" && d.attached[sid] {
		for _, w := range asMaps(d.views[sid], "windows") {
			for _, layer := range asMaps(w, "layers") {
				for _, b := range asMaps(layer, "blocks") {
					id := str(b, "block_id")
					// The focused shell already has a data connection on the way.
					if id != "" && d.streams[id] == nil && !d.preparing(id) && str(b, "creator_name") == terminal && len(wanted) < maxPrefetchedPanes {
						wanted[id] = sid
					}
				}
			}
		}
	}
	return wanted
}

// These tickets need no more control traffic. Start the other tabs even
// while the mount worker is still reading the first pane's grid replies.
func (d *publicDesktop) startSiblingTabs(sid string) {
	if sid == "" || len(d.startupTabs.panes) == 0 {
		return
	}
	tickets := d.takeStartupTabs(sid)
	for bid := range d.previewTargets(sid) {
		ticket := tickets[bid]
		if ticket == nil || d.previews[bid] != nil || d.watched[bid] || d.restored[bid] != "" || d.background[bid].paused {
			continue
		}
		p := &prefetchedPane{sid: sid, bid: bid, stop: make(chan struct{}), startup: ticket}
		d.keepPreview(p)
		go d.readAhead(p, str(ticket.result, "ticket"))
	}
}

// Only the desktop loop changes the prefetch set. Late ticket replies from
// another session are ignored, even when a tab has already been revisited.
func (d *publicDesktop) prefetch(sid string) error {
	d.previewSession = sid
	wanted := d.previewTargets(sid)
	if other := d.completedSession(sid); other != "" {
		wanted[d.completedPane] = other
	}
	for bid, p := range d.previews {
		// An explicit paste targets a mounted, off-session pane. It can
		// outlive a metadata refresh but never a move or an eviction.
		if p.inputSize.cols != 0 && sid != "" && d.background[bid].session == p.sid &&
			windowFor(d.views[p.sid], bid) != nil {
			continue
		}
		if wanted[bid] != p.sid {
			p.close()
			delete(d.previews, bid)
		}
	}
	for bid, session := range wanted {
		if d.previews[bid] == nil {
			if err := d.openPreview(session, bid); err != nil {
				return err
			}
		}
	}
	return nil
}

func (d *publicDesktop) keepPreview(p *prefetchedPane) {
	if d.previews == nil {
		d.previews = map[string]*prefetchedPane{}
		d.openSlots = make(chan struct{}, maxTerminalOpens)
	}
	p.budget = &d.previewBytes
	d.previews[p.bid] = p
}

func (d *publicDesktop) openPreview(session, bid string) error {
	id, err := d.sendControl(prefetchPrefix, "data.connect", M{"session_id": session, "block_id": bid, "data_ref_id": "terminal", "subprotocol": dataProtocol})
	if err != nil {
		return err
	}
	p := &prefetchedPane{
		sid: session, bid: bid, request: id, stop: make(chan struct{}),
		resume: d.background[bid].paused,
	}
	if p.resume {
		// A snapshot includes the whole scrollback. Probe one distant
		// cell, but bound the reply even if the server ignores area.
		// Untrimmed VT preserves blank lines and physical wraps on API 31.
		point := M{"tag": "screen", "x": 0, "y": maxCompletionRows}
		p.history, err = d.sendControl(prefetchPrefix, "block.method", M{
			"session_id": session, "block_id": bid, "method": "format",
			"args": M{"area": M{"from": point, "to": point}, "format": "vt",
				"trim": false, "unwrap": false, "max_bytes": previewProbeLimit},
		})
		if err != nil {
			return err
		}
		// Overlap the WebSocket upgrade with both control replies.
		p.dial = d.startTerminalDial()
	}
	d.keepPreview(p)
	return nil
}

// Input can be addressed to a parked pane, for example when a file
// finishes uploading in the background. Prepare a bounded snapshot in
// parallel with the write. Do not read it until the server accepts input.
func (d *publicDesktop) previewInput(session, bid, data string) (*prefetchedPane, error) {
	size := d.sizes[bid]
	if len(data) == 0 || len(data) >= backgroundOutputLimit || d.previews[bid] != nil ||
		d.background[bid].session != session || size.cols < 2 || size.rows < 2 {
		return nil, nil
	}
	if err := d.openPreview(session, bid); err != nil {
		return nil, err
	}
	p := d.previews[bid]
	p.inputSize, p.waitingInput = size, true
	return p, nil
}

// A selection racing the snapshot takes the preview through watch instead.
// Only the desktop loop may promote a stream or write to the JSON encoder.
func (d *publicDesktop) showInputPreview(p *prefetchedPane) error {
	if d.previews[p.bid] != p || !d.background[p.bid].paused {
		return nil
	}
	delete(d.previews, p.bid)
	stream, replay, _ := p.activate(p.inputSize, d.clientID)
	if stream == nil {
		p.close()
		return nil
	}
	d.streams[p.bid] = stream
	d.background[p.bid] = backgroundPane{session: p.sid}
	if err := d.encoder.Encode(M{"type": "saurus.background_output", "block_id": p.bid}); err != nil {
		return err
	}
	return d.encoder.Encode(M{"type": "replay", "block_id": p.bid, "data": replay})
}

func (d *publicDesktop) startPreview(p *prefetchedPane) {
	if p.history == "" && p.request == "" && !p.waitingInput && p.ticket != "" {
		go d.readAhead(p, p.ticket)
		p.ticket = ""
	}
}

func shortPreviewHistory(response M) bool {
	if response["error"] != nil {
		failure := obj(response, "error")
		return str(failure, "code") == "bad_request" && strings.Contains(str(failure, "message"), "outside the terminal")
	}
	// A successful single-cell selection means the terminal is too tall.
	// Multiple rows prove that this server returned the entire screen
	// instead. Never fetch continuation pages for a background preview.
	page := obj(response, "payload")
	content := str(page, "content")
	if !flag(page, "eof", false) || page["id"] != nil || len(content) > previewProbeLimit ||
		num(page, "total", -1) != float64(len(content)) {
		return false
	}
	breaks := strings.Count(content, "\n")
	return breaks > 0 && breaks < maxCompletionRows
}

func (d *publicDesktop) prefetchReply(id string, response M) bool {
	if !strings.HasPrefix(id, prefetchPrefix) {
		return false
	}
	for _, p := range d.previews {
		switch id {
		case p.history:
			p.history = ""
			if !shortPreviewHistory(response) {
				p.request, p.ticket = "", ""
				p.close()
				return true
			}
		case p.request:
			p.request = ""
			p.ticket = str(obj(response, "payload"), "ticket")
			if p.ticket == "" || response["error"] != nil {
				p.history, p.ticket = "", ""
				p.close()
				return true
			}
		default:
			continue
		}
		d.startPreview(p)
		break
	}
	return true
}

// A read-ahead stream may be promoted, moved or discarded while its
// notification waits in the desktop queue. Only the original hidden pane
// can make a close require review. Explicit input has its own notice.
func (d *publicDesktop) notePreviewOutput(p *prefetchedPane) error {
	if !d.notifyPaused || d.previews[p.bid] != p || p.inputSize.cols != 0 || p.sid != d.noticeSession {
		return nil
	}
	return d.encoder.Encode(M{"type": "saurus.background_output", "block_id": p.bid})
}

func (d *publicDesktop) readAhead(p *prefetchedPane, ticket string) {
	select {
	case d.openSlots <- struct{}{}:
	case <-p.stop:
		return
	}
	release := sync.OnceFunc(func() { <-d.openSlots })
	defer release()
	defer p.close()
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	if p.dial == nil {
		p.dial = d.startTerminalDial()
	}
	p.mu.Unlock()
	s, err := d.greetTerminal(p.sid, p.dial, ticket)
	if err != nil {
		return
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		s.close()
		return
	}
	if p.claim != nil {
		p.claim <- s
		p.mu.Unlock()
		return
	}
	p.stream = s
	p.mu.Unlock()
	emit := func(replay bool, data []byte) error {
		return d.queuePacket(streamPacket{source: s, id: p.bid, replay: replay, data: data})
	}
	reported := false
	err = s.readTerminal(maxReplayFrame, func(frame []byte) error {
		release()
		if err := p.capture(frame); err != nil {
			return err
		}
		if p.inputSize.cols != 0 {
			return d.queuePacket(streamPacket{preview: p})
		}
		return nil
	}, func(data []byte, metadata bool) error {
		// Ignore the snapshot and grid markers. Report the first subsequent
		// write even if it exceeds the replay budget and retires this stream.
		if !reported && !metadata && len(data) != 0 {
			reported = true
			if err := d.queuePacket(streamPacket{unseen: p}); err != nil {
				return err
			}
		}
		return p.feed(data, metadata, emit)
	})
	p.close()
	if p.live {
		p.cache.discard(false)
		d.queuePacket(streamPacket{source: s, id: p.bid, err: err})
	}
}
