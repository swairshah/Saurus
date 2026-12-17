package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"
	"unicode/utf8"
)

func fields(m M, keys string) M {
	o := M{}
	for _, key := range strings.Fields(keys) {
		if v, ok := m[key]; ok {
			o[key] = v
		}
	}
	return o
}
func addFlavor(layout M) {
	if layout["split"] != nil {
		s := obj(layout, "split")
		addFlavor(obj(s, "before"))
		addFlavor(obj(s, "after"))
		return
	}
	b := obj(layout, "block")
	b["flavor"] = first(str(b, "flavor"), terminal+".shell")
	layout["block"] = b
}
func firstBlock(v M) string {
	if items := list(v, "block_ids"); len(items) > 0 {
		key, _ := items[0].(string)
		return key
	}
	return str(v, "block_id")
}

func creationIDs(method string, v M) {
	switch method {
	case "session.create":
		if rows := asMaps(v, "initial_windows"); len(rows) > 0 {
			v["window_id"] = rows[0]["window_id"]
			v["block_id"] = firstBlock(rows[0])
		}
	case "session.new_window", "session.new_layer", "session.new_split":
		if key := firstBlock(v); key != "" {
			v["block_id"] = key
		}
	}
}
func windowFor(view M, key string) M {
	for _, w := range asMaps(view, "windows") {
		if key == str(w, "window_id") {
			return w
		}
		for _, l := range asMaps(w, "layers") {
			if str(l, "layer_id") == key || findRow(l, "blocks", "block_id", key) != nil {
				return w
			}
		}
	}
	return nil
}
func (r *publicClient) scope(p M) (sid, wid, bid string, err error) {
	sid, wid, bid = str(p, "session_id"), str(p, "window_id"), str(p, "block_id")
	if sid != "" && !strings.HasPrefix(sid, "session:") {
		m, e := r.target(sid, "session", "", "")
		if e != nil {
			err = e
			return
		}
		sid = str(m, "session_id")
	}
	// A plugin can open a side pane around a whole split, including one
	// created since our last snapshot. target.resolve only resolves leaf
	// blocks here. Let the owning session validate the original split ID.
	if anchor := str(p, "anchor_id"); strings.HasPrefix(anchor, "split:") {
		if sid != "" {
			return sid, wid, bid, nil
		}
		for id, view := range r.views {
			for _, w := range asMaps(view, "windows") {
				for _, layer := range asMaps(w, "layers") {
					if remoteNode(obj(layer, "layout")).find(anchor) != nil {
						return id, str(w, "window_id"), bid, nil
					}
				}
			}
		}
		return "", "", "", fmt.Errorf("no attached session contains split %q", anchor)
	}
	key := first(bid, str(p, "anchor_id"), str(p, "layer_id"), wid)
	if key != "" {
		for id, v := range r.views {
			if sid != "" && sid != id {
				continue
			}
			if w := windowFor(v, key); w != nil {
				sid, wid = id, str(w, "window_id")
				bid = first(bid, str(w, "focused_block_id"))
				return
			}
		}
		if str(p, "layer_id") == "" {
			kind := "block"
			if key == wid {
				kind = "window"
			}
			t, e := r.target(key, kind, sid, "")
			if e != nil {
				err = e
				return
			}
			sid, wid = str(t, "session_id"), str(t, "window_id")
			if kind == "block" {
				bid = str(t, "block_id")
			}
		}
	}
	sid = first(sid, r.active)
	if sid == "" {
		t, e := r.target("", "session", "", "")
		if e != nil {
			err = e
			return
		}
		sid = str(t, "session_id")
	}
	view, e := r.attach(sid)
	if e != nil {
		err = e
		return
	}
	wid = first(wid, str(view, "active_window_id"))
	if bid == "" {
		bid = str(windowFor(view, wid), "focused_block_id")
	}
	return
}
func remoteNode(o M) *Node {
	if b := str(o, "block_id"); b != "" {
		return &Node{Block: b}
	}
	s := obj(o, "split")
	if len(s) == 0 {
		return nil
	}
	a, b := remoteNode(obj(s, "before")), remoteNode(obj(s, "after"))
	if a == nil || b == nil {
		return nil
	}
	return &Node{ID: str(s, "split_id"), Direction: str(s, "direction"), Ratio: num(s, "ratio", .5), Before: a, After: b}
}
func remoteWindow(view M) *Window {
	w := &Window{}
	for _, l := range asMaps(view, "layers") {
		if n := remoteNode(obj(l, "layout")); n != nil {
			bounds, err := decodeLayerBounds(l)
			if err != nil {
				bounds = Rect{0, 0, 1, 1}
			}
			n.arrange(bounds)
			w.Layers = append(w.Layers, &Layer{
				ID: str(l, "layer_id"), Kind: str(l, "kind"), Root: n, Bounds: bounds,
				Minimized: str(l, "state") == "minimized" || flag(l, "minimized", false),
			})
		}
	}
	return w
}
func resizeArguments(window M, bid string, p M) (M, error) {
	dir, identity := str(p, "direction"), str(p, "split_id")
	w := remoteWindow(window)
	var pair *Node
	for _, l := range w.Layers {
		if identity != "" {
			if n := l.Root.find(identity); n != nil {
				pair = n
				break
			}
			continue
		}
		if l.Root.find(bid) == nil {
			continue
		}
		for n := l.Root; n.Block == ""; {
			if dir == n.Direction {
				pair = n
			}
			if n.Before.find(bid) != nil {
				n = n.Before
			} else {
				n = n.After
			}
		}
	}
	if pair == nil || pair.Block != "" {
		return nil, fmt.Errorf("no matching split")
	}
	left, right := pair.Before.leaves(), pair.After.leaves()
	return M{"session_id": p["session_id"], "direction": pair.Direction, "before_block_id": left[len(left)-1], "after_block_id": right[0], "ratio": clamp(num(p, "ratio", pair.Ratio+num(p, "delta", 0)), .01, .99)}, nil
}

// A public server needs a block to create a window or floating layer. Use
// temporary onboarding blocks as anchors so no helper terminal is spawned.
// Close only those anchors, including if the move or layer creation fails.
func (r *publicClient) movePane(sid, bid string, source, destination M) (result M, err error) {
	if sid == "" || bid == "" || source == nil {
		return nil, fmt.Errorf("missing pane to move")
	}
	if destination != nil && str(destination, "window_id") == str(source, "window_id") {
		return nil, fmt.Errorf("invalid destination tab")
	}
	var floating M
	for _, l := range asMaps(source, "layers") {
		if str(l, "kind") == "floating" && findRow(l, "blocks", "block_id", bid) != nil {
			floating = l
			break
		}
	}
	var anchors []string
	defer func() {
		for i := len(anchors) - 1; i >= 0; i-- {
			_, e := r.call("block.close", M{"session_id": sid, "block_id": anchors[i]})
			if e != nil && err == nil {
				err = fmt.Errorf("could not remove the temporary onboarding block: %w", e)
			}
		}
	}()
	create := func(method string, options M) (M, error) {
		options["session_id"], options["focus"] = sid, false
		options["layout"] = M{"block": M{"flavor": onboarding + ".onboarding"}}
		v, e := r.call(method, options)
		if e != nil {
			return nil, e
		}
		id := firstBlock(v)
		if id == "" || id == bid {
			return nil, fmt.Errorf("server returned no anchor for %s", method)
		}
		anchors = append(anchors, id)
		return v, nil
	}
	anchor := str(destination, "focused_block_id")
	if destination == nil {
		destination, err = create("session.new_window", M{})
		if err != nil {
			return nil, err
		}
		anchor = firstBlock(destination)
	}
	wid := str(destination, "window_id")
	if floating != nil {
		layer, e := create("session.new_layer", M{"window_id": wid, "bounds": floating["bounds"]})
		if e != nil {
			return nil, e
		}
		anchor = firstBlock(layer)
	}
	if anchor == "" || anchor == bid {
		return nil, fmt.Errorf("invalid destination pane")
	}
	_, err = r.call("session.move_block", M{"session_id": sid, "block_id": bid, "anchor_block_id": anchor, "direction": "horizontal", "side": "after", "ratio": .5})
	if err != nil {
		return nil, err
	}
	if _, err = r.call("session.focus_block", M{"session_id": sid, "block_id": bid}); err != nil {
		return nil, err
	}
	r.active = sid
	return M{"session_id": sid, "window_id": wid, "block_id": bid}, nil
}

func blockParameters(sid, bid string, p M) (M, error) {
	a := obj(p, "args")
	delete(a, "block_id")
	delete(a, "session_id")
	switch str(p, "method") {
	case "write":
		if raw, ok := a["base64"].(string); ok {
			bytes, err := base64.StdEncoding.DecodeString(raw)
			if err != nil || !utf8.Valid(bytes) {
				return nil, fmt.Errorf("the server requires UTF-8 terminal input")
			}
			p["args"] = M{"data": string(bytes)}
		}
	case "resize":
		// Older desktop builds may send provisional zero cell metrics.
		// A grid-only resize preserves the server's previous pixel size.
		if num(a, "cell_width_px", 0) == 0 || num(a, "cell_height_px", 0) == 0 {
			delete(a, "cell_width_px")
			delete(a, "cell_height_px")
		}
		if a["cols"] != nil {
			a["columns"] = a["cols"]
			delete(a, "cols")
		}
	case "format":
		delete(a, "active")
	}
	return M{"session_id": sid, "block_id": bid, "method": p["method"], "args": obj(p, "args")}, nil
}

func (r *publicClient) request(method string, params M) (M, error) {
	// Convert CLI slices and numeric types to their actual JSON representation.
	var p M
	if err := json.Unmarshal(encoded(params), &p); err != nil {
		return nil, err
	}
	if method == "session.create" {
		for _, spec := range asMaps(p, "initial_windows") {
			addFlavor(obj(spec, "layout"))
		}
		v, e := r.call(method, fields(p, "label initial_windows idempotency_key"))
		if e == nil {
			r.active = str(v, "session_id")
			creationIDs(method, v)
		}
		return v, e
	}
	if method == "session.list" || !(strings.HasPrefix(method, "session.") || strings.HasPrefix(method, "block.") || method == "data.connect" || method == "saurus.move_to_tab") {
		switch method {
		case "client.undo_close":
			result, e := r.call(method, M{})
			if e == nil {
				r.active = str(result, "session_id")
			}
			return result, e
		case "saurus.status":
			return r.call("server.status", M{})
		case "server.config_reload", "server.status", "server.version", "server.whoami":
			p = M{}
		case "lua.run":
			return r.runLua(p, nil)
		case "client.action":
			return r.namedAction(p)
		}
		return r.call(method, p)
	}
	sid, wid, bid, e := r.scope(p)
	if e != nil {
		return nil, e
	}
	view, e := r.attach(sid)
	if e != nil {
		return nil, e
	}
	w := windowFor(view, wid)
	p["session_id"] = sid
	if bid != "" {
		p["block_id"] = bid
	}
	if wid != "" {
		p["window_id"] = wid
	}
	if p["undoable_for_secs"] == nil && flag(p, "undo", flag(p, "undoable", false)) {
		p["undoable_for_secs"] = legacyUndoSeconds
	}
	var keys string
	switch method {
	case "session.new_split", "session.new_window", "session.new_layer":
		layout := obj(p, "layout")
		addFlavor(layout)
		p["layout"] = layout
		if method == "session.new_window" {
			keys = "window_label layout focus idempotency_key"
		} else if method == "session.new_layer" {
			if p["bounds"] == nil {
				p["bounds"] = Rect{.16, .14, .68, .68}
			}
			keys = "window_id layout bounds focus idempotency_key"
		} else {
			p["anchor_id"] = first(str(p, "anchor_id"), bid)
			p["side"] = first(str(p, "side"), "after")
			keys = "anchor_id layout direction ratio side focus idempotency_key"
		}
	case "session.view", "session.list_blocks", "session.list_clients", "session.help":
		keys = ""
	case "session.destroy":
		keys = "undoable_for_secs"
	case "session.set_label":
		keys = "label"
	case "session.close_window":
		keys = "window_id undoable_for_secs"
	case "session.set_window_label":
		keys = "window_id label"
	case "session.set_block_label":
		keys = "block_id label"
	case "session.describe_block", "session.detach_block", "session.focus_block":
		keys = "block_id"
	case "session.focus_window":
		keys = "window_id"
	case "session.focus_previous_window", "session.focus_next_window":
		keys = "wrap"
	case "session.focus_next_pane", "session.focus_previous_pane", "session.focus_direction":
		// The public relative methods implicitly use the server's active tab.
		// A desktop can be showing a different tab. Use one explicit focus
		// request so an intervening client switch cannot redirect the action.
		if str(params, "block_id") != "" && w != nil {
			next := remoteWindow(w).paneTarget(method, bid, str(p, "direction"), flag(p, "wrap", false))
			if next == "" || next == bid {
				return M{"revision": view["revision"]}, nil
			}
			method, p["block_id"], keys = "session.focus_block", next, "block_id"
		} else if method == "session.focus_direction" {
			keys = "direction wrap"
		} else {
			keys = "wrap"
		}
	case "session.zoom_block":
		// A toggle is relative to the zoom after the server focuses bid.
		keys = "block_id zoom"
	case "session.move_block":
		keys = "block_id anchor_block_id direction ratio side"
	case "session.swap_blocks":
		if toward := str(p, "toward"); toward != "" {
			other := remoteWindow(w).nearest(bid, toward)
			if other == "" {
				return M{}, nil
			}
			p["other_block_id"] = other
		}
		keys = "block_id other_block_id"
	case "session.float_block":
		if p["bounds"] == nil {
			p["bounds"] = Rect{.16, .14, .68, .68}
		}
		keys = "block_id bounds"
	case "session.resize_layer":
		keys = "layer_id bounds"
	case "session.close_layer":
		keys = "layer_id"
	case "session.set_layer_state":
		if str(p, "state") == "" {
			p["state"] = "normal"
			if flag(p, "minimized", false) {
				p["state"] = "minimized"
			}
		}
		keys = "layer_id state focus"
	case "session.raise_layer", "session.lower_layer":
		keys = "layer_id relative_layer_id"
	case "session.move_window":
		if _, ok := p["index"]; ok {
			idx := max(0, int(num(p, "index", 0)))
			for _, other := range asMaps(view, "windows") {
				if str(other, "window_id") == wid {
					continue
				}
				if idx == 0 {
					p["before_window_id"] = other["window_id"]
					break
				}
				idx--
			}
		}
		keys = "window_id before_window_id"
	case "session.transfer_window":
		if _, err := r.attach(str(p, "to_session_id")); err != nil {
			return nil, err
		}
		keys = "window_id to_session_id before_window_id focus"
	case "session.resize_pane":
		if p["before_block_id"] == nil {
			p, e = resizeArguments(w, bid, p)
			if e != nil {
				return nil, e
			}
		}
		keys = "before_block_id after_block_id direction ratio"
	case "block.close":
		keys = "block_id undoable_for_secs keep_last"
	case "block.method":
		args, err := blockParameters(sid, bid, p)
		if err != nil {
			return nil, err
		}
		return r.call(method, args)
	case "saurus.move_to_tab":
		var dest M
		if target := str(p, "destination"); target != "" {
			dest = findRow(view, "windows", "window_id", target)
			if dest == nil {
				return nil, fmt.Errorf("this host requires an existing destination tab")
			}
		}
		return r.movePane(sid, bid, w, dest)
	default:
		return r.call(method, params)
	}
	v, e := r.call(method, fields(p, "session_id "+keys))
	if e != nil {
		return nil, e
	}
	if method == "session.describe_block" {
		v["session_id"] = sid
	}
	creationIDs(method, v)
	if strings.HasPrefix(method, "session.focus") || strings.HasPrefix(method, "session.new_") && flag(p, "focus", true) {
		r.active = sid
	}
	if method == "session.transfer_window" && flag(p, "focus", false) {
		r.active = str(p, "to_session_id")
	}
	return v, nil
}
