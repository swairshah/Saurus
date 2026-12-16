package main

import "slices"

// A minimized layer keeps its place in the stack, pane processes and bounds.
// Focusing it is an explicit operation, separate from making it visible.
func (d *Server) setLayerState(peer *Peer, s *Session, w *Window, l *Layer, p M) (bool, error) {
	state := str(p, "state")
	if legacy, ok := p["minimized"].(bool); ok && state == "" {
		state = "normal"
		if legacy {
			state = "minimized"
		}
	}
	if state != "minimized" && state != "normal" {
		return false, badRequest("expected normal or minimized")
	}
	focus := flag(p, "focus", false)
	minimize := state == "minimized"
	if minimize && (l.Kind != "floating" || focus) {
		return false, badRequest("cannot minimize the tiled layer or focus a minimized layer")
	}
	changed := minimize != l.Minimized
	if !changed && !focus {
		return false, nil
	}
	if minimize {
		var next *Layer
		for _, other := range w.Layers {
			if other == l || other.Minimized {
				continue
			}
			if next == nil || other.lastUsed > next.lastUsed {
				next = other
			}
		}
		if next == nil {
			return false, badRequest("at least one layer must remain visible")
		}
		if w.layer(w.Focus) == l {
			w.Focus = next.preferredBlock()
			w.recordFocus()
		}
		if w.layer(w.Zoom) == l {
			w.Zoom = ""
		}
	} else if focus {
		key := l.preferredBlock()
		if key == "" {
			return false, badRequest("empty layer")
		}
		if l.Kind == "floating" && w.Layers[len(w.Layers)-1] != l {
			w.Layers = move(w.Layers, l, len(w.Layers))
			changed = true
		}
		if w.Focus != key || s.Active != w.ID {
			changed = true
		}
		if changed {
			w.Zoom = ""
			d.focus(peer, s, w, key)
		}
	}
	l.Minimized = minimize
	return changed, nil
}
func (l *Layer) preferredBlock() string {
	keys := l.Root.leaves()
	for i := len(l.focusOrder) - 1; i >= 0; i-- {
		if slices.Contains(keys, l.focusOrder[i]) {
			return l.focusOrder[i]
		}
	}
	if len(keys) > 0 {
		return keys[0]
	}
	return ""
}

func (w *Window) recordFocus() {
	if l := w.layer(w.Focus); l != nil {
		w.recordedFocus = w.Focus
		w.focusCounter++
		if n := len(l.focusOrder); n == 0 || l.focusOrder[n-1] != w.Focus {
			l.focusOrder = slices.DeleteFunc(l.focusOrder, func(id string) bool {
				return id == w.Focus || l.Root.find(id) == nil
			})
			l.focusOrder = append(l.focusOrder, w.Focus)
		}
		l.lastUsed = w.focusCounter
	}
}
