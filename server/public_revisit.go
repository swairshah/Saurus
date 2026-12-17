package main

import (
	"context"
	"fmt"
	"sync"
	"time"
)

// A retained terminal still owns or requests its grid on the control
// connection. Its data ticket and greeting can be abandoned independently
// of that grid. A measured mount, by contrast, must finish in wire order.
const restorePrefix = "restore:"

type displayRestore struct {
	ctx         context.Context
	cancel      context.CancelFunc
	activations int // queued visibility-only watches for these same panes
	firstActive string
}

func (d *publicDesktop) displayRestore(session string, opens []*terminalOpen) *displayRestore {
	if session == "" || !d.orderedWrites || len(opens) == 0 || len(opens) > maxTerminalOpens {
		return nil
	}
	for _, o := range opens {
		if o.sid != session || o.mode != "" || o.resize != nil || o.dial != nil || !d.measuredTerminal(o.sid, o.bid) {
			return nil
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &displayRestore{ctx: ctx, cancel: cancel}
}

func (m *mountBatch) restoreDisplays(r *publicClient) error {
	ctx := m.display.ctx
	defer m.display.cancel()
	var group sync.WaitGroup
	defer group.Wait()
	for _, o := range m.restoring {
		open, err := r.requestDisplay(o.sid, o.bid, nil)
		if err != nil {
			m.display.cancel()
			return err
		}
		group.Go(func() { o.stream, o.err = open(ctx) })
	}
	return nil
}

// Send in control order and let the caller finish each greeting independently.
// Late tickets go only to this request, never to the following grid batch.
func (r *publicClient) requestDisplay(sid, bid string, selection *selectedDisplay) (func(context.Context) (*terminalStream, error), error) {
	var batch controlBatch
	q := batch.terminalTicket(sid, bid)
	reply := make(chan M, 1)
	id, err := r.sendRequest(restorePrefix, q.method, q.params, reply)
	if err != nil {
		r.restoreReplies.Delete(id)
		return nil, err
	}
	dial := r.startTerminalDial()
	return func(ctx context.Context) (*terminalStream, error) {
		defer dial.cancel()
		defer r.restoreReplies.Delete(id)
		select {
		case <-ctx.Done():
			return nil, nil
		case <-r.closed:
			return nil, r.readError
		case <-time.After(12 * time.Second):
			return nil, fmt.Errorf("data.connect timed out")
		case message := <-reply:
			q.receive(message)
			if q.err != nil {
				return nil, q.err
			}
			if selection != nil && !selection.beforeGreeting(ctx) {
				return nil, nil
			}
			return r.greetDisplay(ctx, sid, dial, str(q.result, "ticket"))
		}
	}, nil
}

// A local session can start sending its history during AppKit layout. Only
// the measured watch can reflow the snapshot, claim the grid and send input.
type selectedDisplay struct {
	sid, bid string
	ready    chan *terminalStream
	cancel   context.CancelFunc
	measured chan struct{}
	claimed  chan struct{}
}

// A forwarded Unix socket can have a long round trip. If layout beats the
// ticket, use the usual grid-first order so a full-screen app doesn't send
// an obsolete screen while ownership is changing.
func (p *selectedDisplay) beforeGreeting(ctx context.Context) bool {
	select {
	case <-p.measured:
		select {
		case <-p.claimed:
			return true
		case <-ctx.Done():
			return false
		}
	default:
		return true
	}
}

func (d *publicDesktop) prepareDisplay(sid, bid string) {
	if networkEndpoint(d.endpoint) || !d.orderedWrites || !d.orderedResizes ||
		!d.attached[sid] || d.restored[bid] != "" || d.previews[bid] != nil ||
		d.background[bid].paused || flag(d.details[bid], "exited", false) {
		return
	}
	// Split panes need a single group of measurements. Keep their normal
	// batched open even when one sibling reports its size early.
	layers := asMaps(windowFor(d.views[sid], bid), "layers")
	if len(layers) != 1 || flag(layers[0], "minimized", false) || str(layers[0], "state") == "minimized" {
		return
	}
	blocks := asMaps(layers[0], "blocks")
	if len(blocks) != 1 || str(blocks[0], "block_id") != bid || str(blocks[0], "creator_name") != terminal {
		return
	}
	p := &selectedDisplay{sid: sid, bid: bid, ready: make(chan *terminalStream),
		measured: make(chan struct{}), claimed: make(chan struct{})}
	open, err := d.requestDisplay(sid, bid, p)
	if err != nil {
		return // The measured watch has the regular connection path.
	}
	ctx, cancel := context.WithTimeout(context.Background(), startupLifetime)
	p.cancel = cancel
	d.selected = p
	go func() {
		defer cancel()
		defer close(p.ready)
		stream, _ := open(ctx)
		if stream != nil {
			stream.startSnapshot()
			select {
			case p.ready <- stream:
			case <-ctx.Done():
				stream.close()
			}
		}
	}()
}

// Never speculate about a pane that was moved, closed, evicted, or has
// no measured viewport. Looking up this exact block needs no server call.
func (d *publicDesktop) parkedSession(bid string) string {
	pane := d.background[bid]
	if !pane.paused || pane.session == "" || !d.watched[bid] ||
		d.streams[bid] != nil || !d.measuredTerminal(pane.session, bid) {
		return ""
	}
	return pane.session
}

func (d *publicDesktop) canPrepareParked(p M) bool {
	sid := d.parkedSession(str(p, "block_id"))
	return sid != "" && first(str(p, "session_id"), sid) == sid
}

func (d *publicDesktop) replacesDisplay(p M, m *mountBatch) bool {
	sid := str(p, "prefetch_session_id")
	visible := list(p, "visible_blocks")
	if sid == "" || sid == m.session || len(visible) == 0 || !d.sameWatch(p) {
		return false
	}
	for _, id := range visible {
		bid, _ := id.(string)
		if d.parkedSession(bid) != sid {
			return false
		}
	}
	active := str(p, "interactive")
	return active == "" || d.parkedSession(active) == sid
}

// The desktop still retains the old pane. Retire only its data socket,
// acknowledge each superseded watch and leave grid ownership unchanged.
func (d *publicDesktop) parkDisplay(m *mountBatch, activations <-chan M) error {
	m.discard()
	for _, o := range m.restoring {
		d.background[o.bid] = backgroundPane{session: o.sid, paused: true}
	}
	if err := replyDesktop(d.encoder, m.requestID, nil, nil); err != nil {
		return err
	}
	for range m.display.activations {
		if err := replyDesktop(d.encoder, (<-activations)["id"], nil, nil); err != nil {
			return err
		}
	}
	return nil
}
