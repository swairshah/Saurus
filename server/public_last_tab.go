package main

import "time"

// A window can vanish while another client still holds its shell for
// Undo. Only a permanent close sends block_closed for the missing panes.
func (d *publicDesktop) trackEmptySession(sid string, view M, closed map[string]bool) {
	if len(list(view, "windows")) != 0 {
		delete(d.emptied, sid)
		return
	}
	previous := asMaps(d.views[sid], "windows")
	if len(previous) == 0 {
		return
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	found := false
	for _, window := range previous {
		for _, layer := range asMaps(window, "layers") {
			for _, block := range asMaps(layer, "blocks") {
				id := str(block, "block_id")
				// The close can also arrive while session.view is in flight.
				if id == "" || (!closed[id] && !d.closedIDs[id]) {
					return
				}
				found = true
			}
		}
	}
	if found {
		if d.emptied == nil {
			d.emptied = make(map[string]float64)
		}
		d.emptied[sid] = num(view, "revision", -1)
	}
}

// Rex leaves the session in place when the last window closes. A manual
// close must hold the whole session for Undo, since destroying an empty
// session after closing its window would also release its hidden PTYs.
func (d *publicDesktop) closeLastTab(method string, p M) (M, error) {
	sid := str(p, "session_id")
	fallback := func() (M, error) {
		if method == "saurus.close_empty_session" {
			return M{}, nil
		}
		// Another client added a tab. Close only the original target.
		return d.request(method, p)
	}
	if sid == "" || !d.attached[sid] {
		return fallback()
	}
	if method == "saurus.close_empty_session" {
		if revision, ok := d.emptied[sid]; !ok || revision != num(p, "revision", -2) {
			return fallback()
		}
	}
	// session.view omits detached blocks. Check both public views in a
	// single round trip and reject a layout change during that inspection.
	var batch controlBatch
	args := M{"session_id": sid}
	view := batch.add("session.view", args)
	blocks := batch.add("session.list_blocks", args)
	// A range closes in order, often before the next desktop snapshot.
	// Earlier closes need a refresh but are already reflected in this
	// inspection. Only a change during the exchange invalidates its result.
	d.mu.Lock()
	pending := d.revisions[sid]
	delete(d.revisions, sid)
	d.mu.Unlock()
	err := d.exchange(batch, 12*time.Second)
	d.mu.Lock()
	changed := d.revisions[sid] || d.closedIDs[sid] || d.reloadViews
	if pending {
		d.revisions[sid] = true
	}
	d.mu.Unlock()
	if err != nil {
		return nil, err
	}
	if changed || view.err != nil || blocks.err != nil || !coversSession(method, p, view.result, blocks.result) {
		return fallback()
	}
	return d.call("session.destroy", fields(p, "session_id undoable_for_secs"))
}

func coversSession(method string, p, view, inventory M) bool {
	if sid := str(p, "session_id"); sid == "" || str(view, "session_id") != sid {
		return false
	}
	blocks, ok := inventory["blocks"].([]any)
	if !ok {
		return false
	}
	windows, ok := view["windows"].([]any)
	if !ok && view["windows"] != nil {
		return false
	}
	if method == "saurus.close_empty_session" {
		revision := num(p, "revision", -1)
		return len(blocks) == 0 && len(windows) == 0 &&
			revision >= 0 && revision == num(view, "revision", -2)
	}
	if method != "session.close_window" && method != "block.close" {
		return false
	}
	expected := list(p, "last_tab_blocks")
	if len(windows) != 1 || len(expected) == 0 || len(expected) != len(blocks) {
		return false
	}
	window, _ := windows[0].(M)
	wid := str(window, "window_id")
	if wid == "" || method == "session.close_window" && str(p, "window_id") != wid {
		return false
	}
	ids := make(map[string]bool, len(expected))
	for _, id := range expected {
		bid, ok := id.(string)
		if !ok || bid == "" || ids[bid] {
			return false
		}
		ids[bid] = true
	}
	if method == "block.close" && (len(ids) != 1 || !ids[str(p, "block_id")]) {
		return false
	}
	for _, item := range blocks {
		b, ok := item.(M)
		if !ok || str(b, "placement") != "placed" || str(b, "window_id") != wid || !ids[str(b, "block_id")] {
			return false
		}
		delete(ids, str(b, "block_id"))
	}
	return true
}
