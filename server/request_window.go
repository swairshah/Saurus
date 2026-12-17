package main

import (
	"fmt"
	"slices"
	"strings"
)

// saurusMoveToTab handles saurus.move_to_tab.
func (c *call) saurusMoveToTab() (any, error) {
	d, peer, p, ok, key, s, w, ev, b, l := c.d, c.peer, c.p, c.ok, c.key, c.s, c.w, c.ev, c.b, c.l
	dest := s.window(str(p, "destination"))
	if str(p, "destination") != "" && (dest == nil || dest == w) {
		return nil, fmt.Errorf("invalid destination tab")
	}
	if dest != nil {
		if err := capacity("panes", d.opts.maxPanes, len(dest.keys()), 1); err != nil {
			return nil, err
		}
	} else if len(w.keys()) > 1 {
		if err := capacity("windows", d.opts.maxWindows, len(s.Windows), 1); err != nil {
			return nil, err
		}
	}
	s.detach(w, b)
	s.Detached = remove(s.Detached, b)
	if dest == nil {
		dest = &Window{ID: id("window"), Focus: key}
		s.Windows = append(s.Windows, dest)
	}
	if l.Kind == "floating" {
		floating := layer(&Node{Block: key}, true)
		floating.Bounds = l.Bounds
		dest.Layers = append(dest.Layers, floating)
	} else if len(dest.Layers) == 0 {
		dest.Layers = []*Layer{layer(&Node{Block: key}, false)}
	} else {
		dest.layer(dest.Focus).Root.find(dest.Focus).split(p, &Node{Block: key})
	}
	d.focus(peer, s, dest, key)
	ev["window_id"] = dest.ID
	ok["window_id"] = dest.ID
	return c.done("session_view_changed")
}

// sessionDetachBlock handles session.detach_block.
func (c *call) sessionDetachBlock() (any, error) {
	s, w, b := c.s, c.w, c.b
	s.detach(w, b)
	return c.done("session_view_changed")
}

// sessionSetWindowLabel handles session.set_window_label.
func (c *call) sessionSetWindowLabel() (any, error) {
	p, s, w, ev := c.p, c.s, c.w, c.ev
	label, err := normalizedLabel(p, "label")
	if err != nil {
		return nil, err
	}
	if w.Label == first(label, defaultLabel("Window", w.ID)) {
		return M{"revision": s.Revision}, nil
	}
	w.Label = first(label, defaultLabel("Window", w.ID))
	ev["label"] = w.Label
	return c.done("window_label_changed")

}

// sessionCloseWindow handles session.close_window.
func (c *call) sessionCloseWindow() (any, error) {
	d, peer, p, ok, s, w, previousActive, undo, keep := c.d, c.peer, c.p, c.ok, c.s, c.w, c.previousActive, c.undo, c.keep
	keys := w.keys()
	if expected := list(p, "last_tab_blocks"); peer.gui && expected != nil {
		// A new split may have arrived while the close was queued.
		// Check the reviewed set under the same lock as the close.
		if len(expected) != len(keys) || slices.ContainsFunc(keys, func(id string) bool {
			return !slices.Contains(expected, any(id))
		}) {
			return nil, closeSelectionConflict()
		}
	}
	closed := d.closingBlocks(s, keys, undo)
	d.closeWindow(s, w, undo, keep)
	d.afterClose(s, w, previousActive, closed)
	ok["revision"] = s.Revision
	return ok, nil
}

// blockClose handles block.close.
func (c *call) blockClose() (any, error) {
	d, p, ok, key, s, w, previousActive, undo, keep := c.d, c.p, c.ok, c.key, c.s, c.w, c.previousActive, c.undo, c.keep
	if len(w.keys()) == 1 && flag(p, "keep_last", false) {
		return nil, badRequest("the window must keep a block")
	}
	ok["block_id"] = key
	closed := d.closingBlocks(s, []string{key}, undo)
	d.closeBlock(s, w, key, undo, keep)
	d.afterClose(s, w, previousActive, closed)
	ok["revision"] = s.Revision
	return ok, nil
}

// sessionFocusNextWindow handles session.focus_next_window, session.focus_previous_window.
func (c *call) sessionFocusNextWindow() (any, error) {
	method, p, key, s, w := c.method, c.p, c.key, c.s, c.w
	n := len(s.Windows)
	delta := 1
	if strings.Contains(method, "previous") {
		delta = -1
	}
	idx := slices.Index(s.Windows, w) + delta
	if (idx < 0 || idx >= n) && !flag(p, "wrap", false) {
		return M{"revision": s.Revision}, nil
	}
	w = s.Windows[(idx+n)%n]
	key = w.Focus
	c.w, c.key = w, key
	return c.sessionFocusWindow()
}

// sessionFocusWindow handles session.focus_window, session.focus_block.
func (c *call) sessionFocusWindow() (any, error) {
	d, peer, sid, key, s, w, ev := c.d, c.peer, c.sid, c.key, c.s, c.w, c.ev
	if s.Active == w.ID && w.Focus == key {
		crossing := d.Active != sid
		d.focus(peer, s, w, key)
		if crossing {
			d.event("active_window_changed", ev)
		}
		return M{"revision": s.Revision}, nil
	}
	d.focus(peer, s, w, key)
	ev["window_id"] = w.ID
	ev["block_id"] = key
	return c.done("active_window_changed")
}

// sessionFocusNextPane handles session.focus_next_pane, session.focus_previous_pane, session.focus_direction.
func (c *call) sessionFocusNextPane() (any, error) {
	d, peer, method, p, key, s, w, ev := c.d, c.peer, c.method, c.p, c.key, c.s, c.w, c.ev
	next := w.paneTarget(method, key, str(p, "direction"), flag(p, "wrap", false))
	if next == "" || next == w.Focus {
		return M{"revision": s.Revision}, nil
	}
	d.focus(peer, s, w, next)
	ev["block_id"] = next
	return c.done("session_view_changed")
}

// sessionMoveWindow handles session.move_window, session.transfer_window.
func (c *call) sessionMoveWindow() (any, error) {
	d, peer, method, p, ok, key, s, w := c.d, c.peer, c.method, c.p, c.ok, c.key, c.s, c.w
	dest := s
	if method == "session.transfer_window" {
		to := str(p, "to_session_id")
		dest = d.session(to)
		if dest == nil || dest.ID != to || dest == s {
			return nil, badRequest("to_session_id must identify a different session")
		}
	}
	if dest != s {
		if err := capacity("windows", d.opts.maxWindows, len(dest.Windows), 1); err != nil {
			return nil, err
		}
	}
	old := slices.Index(s.Windows, w)
	i := int(num(p, "index", float64(len(dest.Windows))))
	if before := str(p, "before_window_id"); before != "" {
		v := dest.window(before)
		if v == nil || v.ID != before || v == w {
			return nil, badRequest("before_window_id must identify a different window in the destination")
		}
		i = slices.Index(dest.Windows, v)
		if dest == s && old < i {
			i--
		}
	}
	if dest == s && old == max(0, min(i, len(s.Windows)-1)) {
		return M{"revision": s.Revision}, nil
	}
	s.Windows = remove(s.Windows, w)
	dest.Windows = slices.Insert(dest.Windows, max(0, min(i, len(dest.Windows))), w)
	// Reordering never changes the active terminal. Only a transfer may request focus.
	if dest != s && (flag(p, "focus", false) || len(dest.Windows) == 1) {
		d.focus(peer, dest, w, key)
	}
	if dest != s {
		d.tidy()
		d.event("session_view_changed", M{"session_id": dest.ID})
		ok["to_revision"] = dest.Revision
	}
	return c.done("session_view_changed")
}

// sessionNewSplit handles session.new_split, session.new_layer.
func (c *call) sessionNewSplit() (any, error) {
	d, peer, method, p, ok, key, s, w, cwd, ev := c.d, c.peer, c.method, c.p, c.ok, c.key, c.s, c.w, c.cwd, c.ev
	anchor := first(str(p, "anchor_id"), key)
	parent := w.layer(anchor)
	if parent == nil {
		return nil, fmt.Errorf("unknown anchor")
	}
	if err := d.allowLayout(len(w.keys()), obj(p, "layout")); err != nil {
		return nil, err
	}
	var bounds Rect
	if method == "session.new_layer" {
		var err error
		bounds, err = floatingBounds(p, peer)
		if err != nil {
			return nil, err
		}
	}
	node, e := d.layout(obj(p, "layout"), cwd, 0, s.ID, peer)
	if e != nil {
		return nil, e
	}
	if method == "session.new_layer" {
		newLayer := layer(node, true)
		newLayer.Bounds = bounds
		w.Layers = append(w.Layers, newLayer)
		ok["layer_id"] = newLayer.ID
	} else {
		a := parent.Root.find(anchor)
		a.split(p, node)
		ok["anchor_id"] = anchor
		ok["split_ids"] = node.appendSplitIDs([]string{a.ID})
	}
	ids := node.leaves()
	if flag(p, "focus", false) {
		d.focus(peer, s, w, ids[0])
	}
	ok["block_ids"] = ids
	ok["block_id"] = ids[0]
	ev["block_id"] = ids[0]
	return c.done("block_created")
}

// sessionZoomBlock handles session.zoom_block.
func (c *call) sessionZoomBlock() (any, error) {
	d, peer, p, ok, key, s, w, previousActive := c.d, c.peer, c.p, c.ok, c.key, c.s, c.w, c.previousActive
	// Focus first. Returning from a float may restore the target's
	// tiled zoom before a toggle. Each actual change has its own
	// public revision, while the desktop only needs the final state.
	changed := s.Active != w.ID || w.Focus != key
	if changed {
		defer d.batchDesktopChanges()()
	}
	d.focus(peer, s, w, key)
	if changed {
		d.tidy()
		d.layoutChanged(s, previousActive)
		previousActive = s.Active
		c.previousActive = previousActive
	}
	zoom := flag(p, "zoom", flag(p, "zoomed", w.Zoom != key))
	ok["block_id"] = key
	ok["zoomed"] = zoom
	if zoom == (w.Zoom == key) {
		ok["revision"] = s.Revision
		return ok, nil
	}
	w.Zoom = ""
	if zoom {
		w.Zoom = key
	}
	if w.layer(key).Kind == "tiled" {
		w.TiledZoom = w.Zoom
	}
	return c.done("session_view_changed")
}

// sessionResizePane handles session.resize_pane.
func (c *call) sessionResizePane() (any, error) {
	p, key, s, w, l := c.p, c.key, c.s, c.w, c.l
	if before := str(p, "before_block_id"); before != "" {
		l = w.layer(before)
		if l == nil {
			return nil, badRequest("unknown pane")
		}
	}
	split := l.Root.find(str(p, "split_id"))
	if split == nil {
		for n := l.Root; n != nil && n.Block == ""; {
			left := n.Before.find(first(str(p, "before_block_id"), key)) != nil
			if n.Direction == str(p, "direction") && (str(p, "after_block_id") == "" || n.After.find(str(p, "after_block_id")) != nil && left) {
				split = n
			}
			if left {
				n = n.Before
			} else {
				n = n.After
			}
		}
	}
	if split == nil || split.ID == "" {
		return nil, fmt.Errorf("no matching border")
	}
	ratio := num(p, "ratio", 0)
	if _, explicit := p["ratio"]; !explicit && p["delta"] != nil {
		ratio = clamp(split.Ratio+num(p, "delta", 0), .05, .95)
	}
	if !(ratio > 0 && ratio < 1) {
		return nil, badRequest("ratio must be greater than 0 and less than 1")
	}
	if split.Ratio == ratio {
		return M{"revision": s.Revision}, nil
	}
	split.Ratio = ratio
	return c.done("session_view_changed")
}

// sessionSwapBlocks handles session.swap_blocks, session.move_block.
func (c *call) sessionSwapBlocks() (any, error) {
	d, peer, method, p, ok, key, s, w, l := c.d, c.peer, c.method, c.p, c.ok, c.key, c.s, c.w, c.l
	other := first(str(p, "other_block_id"), str(p, "anchor_block_id"), w.nearest(key, str(p, "toward")))
	dest := s.window(other)
	if dest == nil || other == key || d.blocks[other] == nil {
		return nil, fmt.Errorf("invalid destination")
	}
	a := l.Root.find(key)
	z := dest.layer(other).Root.find(other)
	followSource := s.Active == w.ID && w.Focus == key
	followOther := s.Active == dest.ID && dest.Focus == other
	if method == "session.swap_blocks" {
		if w != dest {
			if w.Focus == key {
				w.Focus = other
			}
			if dest.Focus == other {
				dest.Focus = key
			}
		}
		a.Block, z.Block = z.Block, a.Block
	} else {
		if dest != w {
			if err := capacity("panes", d.opts.maxPanes, len(dest.keys()), 1); err != nil {
				return nil, err
			}
		}
		var removed string
		l.Root, removed = l.Root.cutSplit(key)
		if removed != "" {
			ok["removed_split_id"] = removed
		}
		if l.Root == nil {
			w.Layers = remove(w.Layers, l)
		}
		if len(w.Layers) == 0 {
			s.Windows = remove(s.Windows, w)
		}
		z.split(p, a)
		ok["created_split_id"] = z.ID
	}
	if w != dest && followSource {
		d.focus(peer, s, dest, key)
	} else if w != dest && method == "session.swap_blocks" && followOther {
		d.focus(peer, s, w, other)
	}
	return c.done("session_view_changed")
}

// sessionFloatBlock handles session.float_block.
func (c *call) sessionFloatBlock() (any, error) {
	peer, p, ok, key, w, l := c.peer, c.p, c.ok, c.key, c.w, c.l
	bounds, err := floatingBounds(p, peer)
	if err != nil {
		return nil, err
	}
	if l.Kind == "floating" {
		return nil, badRequest(fmt.Sprintf("block %s is already in floating layer %s", key, l.ID))
	}
	n := l.Root.find(key)
	l.Root = l.Root.cut(key)
	if l.Root == nil {
		w.Layers = remove(w.Layers, l)
	}
	f := layer(n, true)
	f.Bounds = bounds
	w.Layers = append(w.Layers, f)
	ok["layer_id"] = f.ID
	return c.done("session_view_changed")
}

// sessionResizeLayer handles session.resize_layer and 4 related methods.
func (c *call) sessionResizeLayer() (any, error) {
	d, peer, method, p, ok, s, w, previousActive, keep, l := c.d, c.peer, c.method, c.p, c.ok, c.s, c.w, c.previousActive, c.keep, c.l
	if k := str(p, "layer_id"); k != "" {
		l = w.layer(k)
	}
	if method == "session.set_layer_state" {
		if l == nil || l.ID != str(p, "layer_id") {
			return nil, &requestError{"not_found", "no such layer", 404}
		}
		changed, e := d.setLayerState(peer, s, w, l, p)
		if e != nil {
			return nil, e
		}
		if !changed {
			return M{"revision": s.Revision}, nil
		}
		return c.done("session_view_changed")
	}
	if l == nil || l.Kind != "floating" {
		return nil, fmt.Errorf("no floating layer")
	}
	switch method {
	case "session.resize_layer":
		bounds, err := floatingBounds(p, peer)
		if err != nil {
			return nil, err
		}
		if bounds == l.Bounds {
			return M{"revision": s.Revision}, nil
		}
		l.Bounds = bounds
	case "session.raise_layer", "session.lower_layer":
		raising := method == "session.raise_layer"
		idx := 0
		if w.Layers[0].Kind == "tiled" {
			idx = 1
		}
		if raising {
			idx = len(w.Layers)
		}
		if relative := str(p, "relative_layer_id"); relative != "" {
			r := w.layer(relative)
			if r == nil || r.Kind != "floating" || r == l {
				return nil, fmt.Errorf("invalid relative layer")
			}
			idx = slices.Index(w.Layers, r)
			if slices.Index(w.Layers, l) < idx {
				idx--
			}
			if raising {
				idx++
			}
		}
		w.Layers = move(w.Layers, l, idx)
	case "session.close_layer":
		ids := l.Root.leaves()
		closed := d.closingBlocks(s, ids, nil)
		if len(w.Layers) == 1 {
			d.closeWindow(s, w, nil, keep)
		} else {
			d.discard(ids)
			w.Layers = remove(w.Layers, l)
		}
		d.afterClose(s, w, previousActive, closed)
		ok["revision"] = s.Revision
		return ok, nil
	}
	return c.done("session_view_changed")
}
