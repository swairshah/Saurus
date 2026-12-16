package main

import (
	"slices"
	"time"
)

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
			stream.c.Close()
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
