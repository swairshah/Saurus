package main

import (
	"slices"
	"time"
)

// Only the control channel can confirm a close. Losing the data socket
// alone still requires the normal release or recovery path. The desktop
// loop calls this after joining any worker that replaces the view.
func (d *publicDesktop) pendingClose(sid, bid string) bool {
	wid := str(windowFor(d.views[sid], bid), "window_id")
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.closedIDs[sid] || d.closedIDs[bid] || wid != "" && d.closedIDs[wid]
}

// Start the data transport and fetch a ticket alongside the view only for
// a confirmed terminal. A coalesced close and Undo still has a live view
// and must go through restoreStreams to retire the old reader first.
func (d *publicDesktop) prepareUndo(hints, result M) {
	sid, bid := str(result, "session_id"), str(result, "block_id")
	terminals := list(hints, "restore_terminals")
	// AppKit defers removing a watch until the next tab is measured. It
	// can already have removed the pane from the layout in the meantime.
	stillVisible := func(id string) bool {
		return d.watched[id] && windowFor(d.views[sid], id) != nil
	}
	if sid == "" || bid == "" || sid != str(hints, "restore_session") ||
		!slices.Contains(terminals, any(bid)) || stillVisible(bid) {
		return
	}
	d.cancelUpgrade()
	d.upgrade, d.prepared, d.preparedAt = d.startTerminalDial(), bid, time.Now()
	launch := terminalLaunch{session: sid}
	for _, raw := range terminals {
		if id, ok := raw.(string); ok && id != "" && id != bid && !stillVisible(id) {
			launch.siblings = append(launch.siblings, id)
			if len(launch.siblings) == maxTerminalOpens-1 {
				break
			}
		}
	}
	if len(launch.siblings) > 0 && d.orderedWrites && d.orderedResizes {
		d.splitOpens = make(map[string]*terminalOpen)
		for _, id := range launch.siblings {
			if d.splitOpens[id] == nil {
				d.splitOpens[id] = &terminalOpen{sid: sid, bid: id, dial: d.startTerminalDial()}
			}
		}
	}
	if d.launches == nil {
		d.launches = map[string]terminalLaunch{}
	}
	d.launches[bid] = launch
}

func (d *publicDesktop) cancelSplitOpens() {
	for _, o := range d.splitOpens {
		o.cancel()
	}
	d.splitOpens = nil
}

// A split needs all its displays at once. Pass the verified tickets to
// the existing grouped startup path after the snapshot worker has joined.
func (d *publicDesktop) primeRestoredSplit() {
	if len(d.splitOpens) == 0 {
		return
	}
	defer d.cancelSplitOpens()
	q, bid := d.launchTicket, d.prepared
	if q == nil || !d.preparing(bid) {
		return
	}
	sid := str(q.params, "session_id")
	if d.previewSession != "" && d.previewSession != sid || d.previews[bid] != nil || d.streams[bid] != nil {
		return
	}
	window := windowFor(d.views[sid], bid)
	joined := false
	for id, o := range d.splitOpens {
		ticket := o.ticket
		if o.sid != sid || ticket == nil || ticket.err != nil || str(ticket.result, "ticket") == "" ||
			d.previews[id] != nil || d.streams[id] != nil || d.restored[id] != "" {
			continue
		}
		for _, layer := range asMaps(window, "layers") {
			if str(findRow(layer, "blocks", "block_id", id), "creator_name") == terminal {
				d.primeDisplay(sid, id, ticket, o.dial)
				o.dial = nil
				joined = true
				break
			}
		}
	}
	if joined {
		d.primeDisplay(sid, bid, q, d.upgrade)
		d.upgrade, d.prepared, d.launchTicket = nil, "", nil
	}
}

// Run on the desktop loop after snapshot has joined. The Mac still has
// the original view, so there will be no mount callback or new watch.
// Retire stale readers first. Their queued packets carry the old pointer
// and cannot replace the new snapshot or disown the restored terminal.
func (d *publicDesktop) restoreStreams() error {
	restored := d.restored
	d.restored = nil
	var opens []*terminalOpen
	var parked controlBatch
	for bid, sid := range restored {
		if preview := d.previews[bid]; preview != nil {
			delete(d.previews, bid)
			preview.close()
		}
		if stream := d.streams[bid]; stream != nil {
			delete(d.streams, bid)
			stream.close()
		}
		if !d.watched[bid] || flag(d.details[bid], "exited", false) {
			continue
		}
		o := &terminalOpen{sid: sid, bid: bid, clientID: d.clientID, mode: "request"}
		if size := d.sizes[bid]; size.cols > 0 && size.rows > 0 {
			args := M{"columns": size.cols, "rows": size.rows}
			if size.width > 0 && size.height > 0 {
				args["cell_width_px"], args["cell_height_px"] = size.width, size.height
			}
			o.resize = M{"method": "resize", "args": args, "session_id": sid, "block_id": bid}
		}
		// A hidden session keeps its grid, not a data channel. Request
		// ownership without taking the grid from another active client.
		if d.background[bid].paused {
			if o.resize != nil {
				parked.add("block.method", o.resize)
			}
			o.own(&parked, "request")
			continue
		}
		opens = append(opens, o)
	}
	for group := range slices.Chunk(opens, maxTerminalOpens) {
		if err := d.openGroup(group); err != nil {
			return err
		}
		if err := d.finishOpens(group); err != nil {
			return err
		}
	}
	return d.exchange(parked, 12*time.Second)
}
