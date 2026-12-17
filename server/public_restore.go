package main

import (
	"slices"
	"time"
)

// Start the data transport and fetch a ticket alongside the view only for
// a confirmed terminal. A coalesced close and Undo still has a live watch
// and must go through restoreStreams to retire the old reader first.
func (d *publicDesktop) prepareUndo(hints, result M) {
	sid, bid := str(result, "session_id"), str(result, "block_id")
	terminals := list(hints, "restore_terminals")
	if sid == "" || bid == "" || sid != str(hints, "restore_session") ||
		!slices.Contains(terminals, any(bid)) || d.watched[bid] {
		return
	}
	d.cancelUpgrade()
	d.upgrade, d.prepared, d.preparedAt = d.startTerminalDial(), bid, time.Now()
	launch := terminalLaunch{session: sid}
	for _, raw := range terminals {
		if id, ok := raw.(string); ok && id != "" && id != bid && !d.watched[id] {
			launch.siblings = append(launch.siblings, id)
		}
	}
	if d.launches == nil {
		d.launches = map[string]terminalLaunch{}
	}
	d.launches[bid] = launch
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
