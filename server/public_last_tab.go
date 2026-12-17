package main

import "time"

// Adjacent tab closes share the server's ordered control queue. Only
// pipeline explicit windows of one attached session. The final reviewed
// close and Undo must wait until the preceding requests have finished.
func (d *publicDesktop) queuedTabClose(p M, writes map[string]pendingWrite) M {
	wid := str(p, "window_id")
	if wid == "" || p["last_tab_blocks"] != nil || p["undoable_for_secs"] == nil ||
		p["block_id"] != nil || p["layer_id"] != nil || p["anchor_id"] != nil {
		return nil
	}
	for sid, view := range d.views {
		if !d.attached[sid] || first(str(p, "session_id"), sid) != sid ||
			findRow(view, "windows", "window_id", wid) == nil {
			continue
		}
		for _, write := range writes {
			if write.closing != sid {
				return nil
			}
		}
		return M{"session_id": sid, "window_id": wid, "undoable_for_secs": p["undoable_for_secs"]}
	}
	return nil
}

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
	automatic := method == "saurus.close_empty_session"
	if automatic {
		if revision, ok := d.emptied[sid]; !ok || revision != num(p, "revision", -2) {
			return M{}, nil
		}
	}
	if sid != "" && d.attached[sid] {
		// A concurrent edit may add a sibling tab, or a pane inside
		// the reviewed tab. Recheck once before deciding what to close.
		for attempt := 0; attempt < 2; attempt++ {
			action, changed, err := d.inspectClose(method, p)
			if err != nil {
				return nil, err
			}
			if changed && !automatic {
				continue
			}
			if action == "session.destroy" {
				return d.call(action, fields(p, "session_id undoable_for_secs"))
			}
			if action == method {
				return d.request(method, p)
			}
			break
		}
	}
	if automatic {
		return M{}, nil
	}
	return nil, closeSelectionConflict()
}

func closeSelectionConflict() error {
	return &requestError{"conflict", "The tab changed. Review it before closing it again.", 409}
}

func (d *publicDesktop) inspectClose(method string, p M) (string, bool, error) {
	sid := str(p, "session_id")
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
	if err != nil || changed {
		return "", changed, err
	}
	if view.err != nil || blocks.err != nil {
		return "", false, nil
	}
	return reviewedClose(method, p, view.result, blocks.result), false, nil
}

// A new sibling narrows a close to the original target. A new split
// inside that target invalidates a whole-tab close, since it would also
// terminate a process the user never reviewed.
func reviewedClose(method string, p, view, inventory M) string {
	if sid := str(p, "session_id"); sid == "" || str(view, "session_id") != sid {
		return ""
	}
	blocks, ok := inventory["blocks"].([]any)
	if !ok {
		return ""
	}
	windows, ok := view["windows"].([]any)
	if !ok && view["windows"] != nil {
		return ""
	}
	if method == "saurus.close_empty_session" {
		revision := num(p, "revision", -1)
		if len(blocks) == 0 && len(windows) == 0 && revision >= 0 && revision == num(view, "revision", -2) {
			return "session.destroy"
		}
		return ""
	}
	expected := list(p, "last_tab_blocks")
	if len(expected) == 0 || (method != "session.close_window" && method != "block.close") {
		return ""
	}
	ids := make(map[string]bool, len(expected))
	for _, id := range expected {
		bid, ok := id.(string)
		if !ok || bid == "" || ids[bid] {
			return ""
		}
		ids[bid] = true
	}
	wid := str(p, "window_id")
	if method == "block.close" {
		bid := str(p, "block_id")
		if len(ids) != 1 || !ids[bid] {
			return ""
		}
		wid = str(findRow(inventory, "blocks", "block_id", bid), "window_id")
	}
	if wid == "" || findRow(view, "windows", "window_id", wid) == nil {
		return ""
	}
	for _, item := range blocks {
		b, ok := item.(M)
		if !ok {
			return ""
		}
		if str(b, "window_id") != wid {
			continue
		}
		bid := str(b, "block_id")
		if method == "block.close" && bid != str(p, "block_id") {
			continue
		}
		if str(b, "placement") != "placed" || !ids[bid] {
			return ""
		}
		delete(ids, bid)
	}
	if len(ids) != 0 {
		return ""
	}
	if len(windows) == 1 && len(expected) == len(blocks) {
		return "session.destroy"
	}
	return method
}
