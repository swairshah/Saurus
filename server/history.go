package main

import (
	"slices"
	"strings"
)

// A principal can use several connections. Keep just its most recent visit to
// each pane, in order. Cursor numbers remain meaningful when panes move or die.
type focusVisit struct {
	id string
	at uint64
}
type focusHistory struct {
	clock  uint64
	visits []focusVisit
}

func (d *Server) noteFocus(peer *Peer, key string) {
	if peer != nil {
		peer.restoreSession = ""
	}
	owner := peer.principal()
	if d.history == nil {
		d.history = make(map[string]*focusHistory)
	}
	h := d.history[owner]
	if h == nil {
		h = &focusHistory{}
		d.history[owner] = h
	}
	if n := len(h.visits); n > 0 && h.visits[n-1].id == key {
		return
	}
	h.clock++
	h.visits = slices.DeleteFunc(h.visits, func(v focusVisit) bool { return v.id == key || d.blocks[v.id] == nil })
	if len(h.visits) >= 200 {
		h.visits = slices.Delete(h.visits, 0, 1)
	}
	h.visits = append(h.visits, focusVisit{key, h.clock})
}

func (d *Server) previousFocus(peer *Peer, p M) (M, error) {
	for _, k := range []string{"session_id", "not_session_id", "window_id", "not_window_id"} {
		want := "session:"
		if strings.HasSuffix(k, "window_id") {
			want = "window:"
		}
		if v := p[k]; v != nil && (v != "" && !strings.HasPrefix(str(p, k), want)) {
			return nil, badRequest("invalid " + k)
		}
	}
	n, ok := p["cursor"].(float64)
	if p["cursor"] != nil && (!ok || n < 0 || n >= 1<<64 || n != float64(uint64(n))) {
		return nil, badRequest("expected a non-negative integer cursor")
	}
	cursor := uint64(n)
	sid, wid := str(p, "session_id"), str(p, "window_id")
	if sid != "" && !peer.gui && peer.revision != 0 && peer.scope == "" && !peer.attached[sid] {
		return nil, &requestError{"conflict", "stream is not attached to session " + sid, 409}
	}
	miss := M{"reversed": false}
	h := d.history[peer.principal()]
	if h == nil {
		return miss, nil
	}
	for i := len(h.visits) - 1; i >= 0; i-- {
		v := h.visits[i]
		if cursor != 0 && v.at >= cursor {
			continue
		}
		b := d.blocks[v.id]
		if b == nil || b.held || b.Placement != "placed" || b.Session == str(p, "not_session_id") || b.Window == str(p, "not_window_id") ||
			(sid != "" && b.Session != sid) || (wid != "" && b.Window != wid) {
			continue
		}
		s := d.session(b.Session)
		if s == nil {
			continue
		}
		w := s.window(v.id)
		if w == nil || (d.Active == s.ID && s.Active == w.ID && w.Focus == v.id) {
			continue
		}
		w.Zoom = ""
		d.focus(peer, s, w, v.id)
		w.recordFocus()
		d.event("active_window_changed", M{"session_id": s.ID, "window_id": w.ID, "block_id": v.id})
		d.event("session_view_changed", M{"session_id": s.ID})
		return M{"reversed": true, "session_id": s.ID, "window_id": w.ID, "block_id": v.id, "cursor": v.at}, nil
	}
	return miss, nil
}
