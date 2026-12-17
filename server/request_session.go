package main

import (
	"slices"
	"strings"
)

// sessionAttach handles session.attach.
func (c *call) sessionAttach() (any, error) {
	d, peer, sid, s := c.d, c.peer, c.sid, c.s
	d.attachClient(peer, sid)
	return M{"client_id": peer.ID, "view": d.view(s)}, nil
}

// sessionDetach handles session.detach.
func (c *call) sessionDetach() (any, error) {
	d, peer, ok, s := c.d, c.peer, c.ok, c.s
	d.clearUndo(func(u undoItem) bool { return u.owner == peer.ID && u.session == s })
	d.detachClient(peer, s)
	return ok, nil
}

// sessionHelp handles session.help.
func (c *call) sessionHelp() (any, error) {
	d := c.d
	return d.help(), nil
}

// sessionView handles session.view.
func (c *call) sessionView() (any, error) {
	d, s := c.d, c.s
	return d.view(s), nil
}

// sessionNewBlock handles session.new_block.
func (c *call) sessionNewBlock() (any, error) {
	d, peer, p, ok, s, ev := c.d, c.peer, c.p, c.ok, c.s, c.ev
	if err := capacity("blocks", d.opts.maxBlocks, len(d.blocks), 1); err != nil {
		return nil, err
	}
	if err := d.checkPaneOptions(p); err != nil {
		return nil, err
	}
	node, e := d.layout(M{"block": p}, home(), 0, s.ID, peer)
	if e != nil {
		return nil, e
	}
	b := d.blocks[node.Block]
	b.Session = s.ID
	b.Placement = "detached"
	s.Detached = append(s.Detached, b)
	ok["block_id"] = b.ID
	ev["block_id"] = b.ID
	return c.done("block_created")
}

// sessionOwnBlock handles session.own_block, session.disown_block.
func (c *call) sessionOwnBlock() (any, error) {
	d, peer, method, p, s := c.d, c.peer, c.method, c.p, c.s
	return d.claim(peer, s, p, method == "session.own_block")
}

// sessionListBlocks handles session.list_blocks.
func (c *call) sessionListBlocks() (any, error) {
	s := c.s
	blocks := s.allBlocks()
	slices.SortFunc(blocks, func(a, b *Block) int { return strings.Compare(a.ID, b.ID) })
	return M{"blocks": publicBlocks(blocks, true)}, nil
}

// sessionNewWindow handles session.new_window.
func (c *call) sessionNewWindow() (any, error) {
	d, peer, p, ok, sid, s, cwd, ev := c.d, c.peer, c.p, c.ok, c.sid, c.s, c.cwd, c.ev
	win, e := d.newWindow(s, p, cwd, peer)
	if e != nil {
		return nil, e
	}
	if flag(p, "focus", true) {
		d.noteFocus(peer, win.Focus)
		d.Active = sid
	}
	ok = M{"window_id": win.ID, "block_ids": win.keys(), "block_id": win.Focus}
	c.ok = ok
	ev = M{"session_id": sid, "window_id": win.ID, "label": win.Label}
	c.ev = ev
	return c.done("window_created")
}

// sessionMove handles session.move.
func (c *call) sessionMove() (any, error) {
	d, p, ok, sid, s := c.d, c.p, c.ok, c.sid, c.s
	idx := int(num(p, "index", float64(len(d.Sessions))))
	if id := str(p, "before_session_id"); id != "" {
		before := d.session(id)
		if before == nil || before.ID != id || before == s {
			return nil, badRequest("before_session_id must identify a different session")
		}
		idx = slices.Index(d.Sessions, before)
		if slices.Index(d.Sessions, s) < idx {
			idx--
		}
	}
	idx = max(0, min(idx, len(d.Sessions)-1))
	if idx != slices.Index(d.Sessions, s) {
		d.Sessions = move(d.Sessions, s, idx)
		moved := M{"session_id": sid}
		if idx+1 < len(d.Sessions) {
			moved["before_session_id"] = d.Sessions[idx+1].ID
		}
		d.event("session_moved", moved)
	}
	return ok, nil
}

// sessionSetLabel handles session.set_label.
func (c *call) sessionSetLabel() (any, error) {
	p, s, ev := c.p, c.s, c.ev
	label, err := normalizedLabel(p, "label")
	if err != nil {
		return nil, err
	}
	if s.Label == first(label, defaultSessionName(s.ID)) {
		return M{"revision": s.Revision}, nil
	}
	s.Label = first(label, defaultSessionName(s.ID))
	ev["label"] = s.Label
	return c.done("session_label_changed")
}

// sessionDestroy handles session.destroy.
func (c *call) sessionDestroy() (any, error) {
	d, ok, s, undo := c.d, c.ok, c.s, c.undo
	d.destroySession(s, undo)
	return ok, nil
}
