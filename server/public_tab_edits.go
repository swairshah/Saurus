package main

// A drag or a keyboard command can submit several edits before the first
// reply arrives. Only independent windows in the same ordered operation
// may pass one another. Never resolve an implicit selection mid-move.
type tabEdit struct {
	method, source, destination, before, window string
	focus                                       bool
}

func (edit *tabEdit) follows(previous *tabEdit) bool {
	return previous != nil && previous.method == edit.method &&
		previous.source == edit.source && previous.destination == edit.destination &&
		previous.before == edit.before && previous.window != edit.window &&
		!(previous.focus && edit.focus)
}

func (d *publicDesktop) queuedTabEdit(method string, p M, writes map[string]pendingWrite) (*tabEdit, M) {
	wid, sid := str(p, "window_id"), str(p, "session_id")
	if wid == "" || p["last_tab_blocks"] != nil || p["index"] != nil ||
		p["block_id"] != nil || p["layer_id"] != nil || p["anchor_id"] != nil {
		return nil, nil
	}
	if method == "session.close_window" && sid == "" {
		for id, view := range d.views {
			if d.attached[id] && findRow(view, "windows", "window_id", wid) != nil {
				sid = id
				break
			}
		}
	}
	if sid == "" || !d.attached[sid] || findRow(d.views[sid], "windows", "window_id", wid) == nil {
		return nil, nil
	}
	edit := &tabEdit{method: method, source: sid, window: wid}
	args := M{"session_id": sid, "window_id": wid}
	switch method {
	case "session.close_window":
		if p["undoable_for_secs"] == nil {
			return nil, nil
		}
		args["undoable_for_secs"] = p["undoable_for_secs"]
	case "session.transfer_window", "session.move_window":
		target := sid
		if method == "session.transfer_window" {
			target = str(p, "to_session_id")
			if target == "" || target == sid || !d.attached[target] {
				return nil, nil
			}
			edit.destination, edit.focus = target, flag(p, "focus", false)
			args["to_session_id"] = target
			if p["focus"] != nil {
				args["focus"] = p["focus"]
			}
		}
		if p["before_window_id"] != nil {
			edit.before = str(p, "before_window_id")
			if edit.before == "" || edit.before == wid || findRow(d.views[target], "windows", "window_id", edit.before) == nil {
				return nil, nil
			}
			args["before_window_id"] = edit.before
		}
	default:
		return nil, nil
	}
	for _, write := range writes {
		if !edit.follows(write.tab) {
			return nil, nil
		}
	}
	return edit, args
}
