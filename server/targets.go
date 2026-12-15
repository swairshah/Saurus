package main

import (
	"slices"
	"strconv"
	"strings"
)

func (d *Server) query(q string, p M) []target {
	kinds, ctx, scope := list(p, "kinds"), obj(p, "context"), obj(p, "scope")
	wants := func(k string) bool { return len(kinds) == 0 || slices.Contains(kinds, any(k)) }
	session := d.session(str(ctx, "block_id"))
	if session == nil {
		session = d.session(str(ctx, "session_id"))
	}
	if key := str(scope, "session"); key != "" {
		session = d.session(key)
		if session == nil {
			t, e := d.resolve(key, "", "session")
			if e != nil {
				return nil
			}
			session = d.session(t.Session)
		}
	}
	if wants("session") && !wants("block") && strings.HasPrefix(q, "block:") {
		if s := d.session(q); s != nil {
			return d.targets(s.ID, "", []any{"session"})
		}
	}
	sid := ""
	if session != nil {
		sid = session.ID
	}
	if session == nil {
		session = d.session(d.Active)
	}
	var w *Window
	if session != nil {
		w = session.window(str(ctx, "block_id"))
		if w == nil {
			w = session.window(session.Active)
		}
		if key := str(scope, "window"); key != "" {
			t, e := d.resolve(key, session.ID, "window")
			if e != nil {
				return nil
			}
			w = session.window(t.Window)
		}
		if q == "" {
			if wants("block") && w != nil {
				q = str(ctx, "block_id")
				if w.layer(q) == nil {
					q = w.Focus
				}
			} else if wants("window") && w != nil {
				q = w.ID
			} else if wants("session") {
				q = session.ID
			}
		}
		if i, e := strconv.Atoi(q); e == nil && i >= 1 && i <= len(session.Windows) && wants("window") {
			q = session.Windows[i-1].ID
		}
	}
	if q == "" {
		return nil
	}
	hits := d.targets(q, sid, kinds)
	if str(scope, "window") != "" && w != nil {
		hits = slices.DeleteFunc(hits, func(t target) bool { return t.Window != w.ID })
	}
	return hits
}
