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
		var batch controlBatch
		q := batch.terminalTicket(o.sid, o.bid)
		reply := make(chan M, 1)
		id, err := r.sendRequest(restorePrefix, q.method, q.params, reply)
		if err != nil {
			r.restoreReplies.Delete(id)
			m.display.cancel()
			return err
		}
		dial := r.startTerminalDial()
		group.Go(func() {
			defer dial.cancel()
			defer r.restoreReplies.Delete(id)
			select {
			case <-ctx.Done():
				return
			case <-r.closed:
				o.err = r.readError
			case <-time.After(12 * time.Second):
				o.err = fmt.Errorf("data.connect timed out")
			case message := <-reply:
				q.receive(message)
				if o.err = q.err; o.err == nil {
					o.stream, o.err = r.greetDisplay(ctx, o.sid, dial, str(q.result, "ticket"))
				}
			}
		})
	}
	return nil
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
