package main

import (
	"fmt"
	"strings"
)

func (s *Session) detached(key string) *Block {
	for _, b := range s.Detached {
		if b.ID == key {
			return b
		}
	}
	return nil
}
func (s *Session) allBlocks() []*Block {
	var blocks []*Block
	for _, w := range s.Windows {
		for _, l := range w.Layers {
			blocks = append(blocks, l.Blocks...)
		}
	}
	return append(blocks, s.Detached...)
}
func (d *Server) dropSession(s *Session) {
	for _, b := range s.allBlocks() {
		d.discard([]string{b.ID})
	}
}
func (s *Session) detach(w *Window, b *Block) {
	l := w.layer(b.ID)
	l.Root = l.Root.cut(b.ID)
	if l.Root == nil {
		w.Layers = remove(w.Layers, l)
	}
	if len(w.Layers) == 0 {
		s.Windows = remove(s.Windows, w)
	}
	b.Window = ""
	b.Layer = ""
	b.Placement = "detached"
	s.Detached = append(s.Detached, b)
}

func (d *Server) claim(p *Peer, s *Session, args M, own bool) (any, error) {
	blocks := []*Block{}
	for _, v := range list(args, "block_ids") {
		key, _ := v.(string)
		b := d.blocks[key]
		if b == nil || (b.Creator != terminal && !(b.Creator == tunnel && b.Owner == p.ID && own)) || b.Session != s.ID {
			return nil, fmt.Errorf("unknown block %q", key)
		}
		blocks = append(blocks, b)
	}
	result := []M{}
	for _, b := range blocks {
		old := b.Owner
		b.waiters = remove(b.waiters, p.ID)
		if own {
			if old == "" || str(args, "mode") != "request" {
				b.Owner = p.ID
			} else if old != p.ID {
				b.waiters = append(b.waiters, p.ID)
			}
		} else if b.Owner == p.ID {
			b.Owner = ""
		}
		d.reassign(b, old)
		result = append(result, M{"owner": b.Owner, "block_id": b.ID})
	}
	return M{"blocks": result}, nil
}
func (d *Server) reassign(b *Block, old string) {
	if b.Owner == "" && len(b.waiters) > 0 {
		b.Owner = b.waiters[0]
		b.waiters = b.waiters[1:]
	}
	if b.Owner != old {
		if t := b.themes[b.Owner]; t != nil {
			b.applyTheme(t)
		}
		if dims, ok := b.desired[b.Owner]; ok {
			d.resizeTerminal(b, dims[0], dims[1], d.peers[b.Owner])
		}
		d.event("block_owner_changed", M{"session_id": b.Session, "block_id": b.ID, "owner": b.Owner, "previous": old})
	}
}
func (d *Server) releasePeer(p *Peer) {
	d.releaseTransientBlocks(p)
	for _, b := range d.blocks {
		delete(b.desired, p.ID)
		delete(b.themes, p.ID)
		b.waiters = remove(b.waiters, p.ID)
		if b.Owner == p.ID {
			b.Owner = ""
			d.reassign(b, p.ID)
		}
	}
}
func (d *Server) resizeTerminal(b *Block, cols, rows int, p *Peer) error {
	if b.Cols == cols && b.Rows == rows {
		return nil
	}
	if err := b.resize(cols, rows); err != nil {
		return err
	}
	payload := M{"session_id": b.Session, "block_id": b.ID, "creator_name": terminal, "columns": cols, "rows": rows, "cell_width_px": b.cellWidth, "cell_height_px": b.cellHeight, "owner": b.Owner}
	if p != nil {
		payload["principal"] = p.summary()["principal"]
	}
	d.event("terminal.size_changed", payload)
	return nil
}
func (d *Server) attachClient(peer *Peer, sid string) {
	if !peer.attached[sid] {
		peer.attach(sid)
		d.event("client_connected", M{"session_id": sid, "client_id": peer.ID, "principal": peer.summary()["principal"], "connected_at": peer.joined})
	}
}
func (d *Server) bootstrap(peer *Peer, p M) (any, error) {
	attach, _ := d.request(peer, "session.attach_all", M{"event_scope": first(str(p, "event_scope"), "session")})
	status, _ := d.request(peer, "server.status", M{})
	result := M{"attach_all": attach, "server_status": status, "client_id": peer.ID}
	requests := list(p, "data_tickets")
	if len(requests) > 8 {
		return nil, fmt.Errorf("too many data ticket requests")
	}
	ids, specified := p["attach_session_ids"].([]any)
	if !specified {
		key := str(p, "preferred_session_id")
		if d.session(key) == nil {
			key = d.Active
		}
		ids = []any{key}
	}
	attached, tickets := []M{}, []M{}
	seen := map[string]bool{}
	for _, id := range ids {
		key, _ := id.(string)
		s := d.session(key)
		if s == nil || s.ID != key || seen[key] {
			continue
		}
		seen[key] = true
		d.attachClient(peer, s.ID)
		entry := M{"session": M{"session_id": s.ID, "label": s.Label}, "view": d.view(s)}
		attached = append(attached, entry)
		if len(attached) == 1 || key == str(p, "preferred_session_id") {
			result["selected_session"] = entry
		}
		if w := s.window(s.Active); w != nil {
			for _, l := range w.Layers {
				if l.Minimized {
					continue
				}
				for _, b := range l.Blocks {
					if w.Zoom != "" && b.ID != w.Zoom {
						continue
					}
					for _, v := range requests {
						req, _ := v.(M)
						if str(req, "creator_name") != b.Creator || str(req, "data_ref_id") != "terminal" {
							continue
						}
						t, e := d.ticketFor(peer, b, req)
						if e != nil {
							return nil, e
						}
						m := t.(M)
						m["block_id"] = b.ID
						m["session_id"] = key
						m["data_ref_id"] = "terminal"
						tickets = append(tickets, m)
						break
					}
				}
			}
		}
	}
	result["attached_sessions"] = attached
	result["data_tickets"] = tickets
	return result, nil
}
func (d *Server) complete(p M) M {
	entries := []M{}
	prefix := str(p, "prefix")
	for _, t := range d.targets("*", str(obj(p, "scope"), "session"), list(p, "kinds")) {
		key := first(t.Block, t.Window, t.Session)
		for form, v := range map[string]string{"id": key, "label": t.Label, "short_id": key[max(0, len(key)-6):]} {
			if v != "" && strings.HasPrefix(v, prefix) {
				entries = append(entries, M{"form": form, "target": t, "value": v})
			}
		}
	}
	return M{"completions": entries}
}
