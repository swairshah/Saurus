package main

import (
	"maps"
	"os"
	"strings"
)

// Public layout nodes carry their rectangle next to either a leaf ID or a
// nested split. The app snapshot and disk format keep the internal layout.
func publicLayout(n *Node) M {
	v := M{"rect": n.Rect}
	if n.Block != "" {
		v["block_id"] = n.Block
		return v
	}
	v["split"] = M{"split_id": n.ID, "ratio": n.Ratio, "direction": n.Direction, "before": publicLayout(n.Before), "after": publicLayout(n.After)}
	return v
}
func (p *Peer) attach(sid string) {
	if p.attached == nil {
		p.attached = map[string]bool{}
	}
	p.attached[sid] = true
}
func (p *Peer) wants(name string, data M) bool {
	if p.scope == "all" || p.attached[str(data, "session_id")] {
		return true
	}
	return p.scope == "session" && (name == "session_created" || name == "session_destroyed" || name == "session_label_changed" || name == "session_state_changed")
}
func (p *Peer) summary() M {
	info := maps.Clone(p.Info)
	if info == nil {
		info = M{}
	}
	if p.gui {
		info["kind"] = "gui"
		info["name"] = "Saurus"
	}
	principal := M{"kind": "peer", "transport": "unix", "uid": os.Getuid(), "gid": os.Getgid()}
	if p.remote != nil {
		principal = M{"kind": "node", "transport": "https", "display": p.principal()}
	}
	v := M{"client_id": p.ID, "info": info, "principal": principal, "connection_state": "connected", "connected_at": p.joined}
	if p.Label != "" {
		v["label"] = p.Label
	}
	return v
}
func (d *Server) clients(sid string) []M {
	result := []M{}
	for _, p := range d.peers {
		if sid == "" || p.attached[sid] || p.gui {
			result = append(result, p.summary())
		}
	}
	return result
}
func (d *Server) view(s *Session) M {
	windows := []M{}
	for _, w := range s.Windows {
		layers := []M{}
		for _, l := range w.Layers {
			layer := M{"layer_id": l.ID, "kind": l.Kind, "bounds": l.Bounds, "layout": publicLayout(l.Root), "blocks": l.Blocks}
			if l.Minimized {
				layer["minimized"] = true
			}
			layers = append(layers, layer)
		}
		window := M{"window_id": w.ID, "label": w.Label, "focused_block_id": w.Focus, "layers": layers}
		if w.Zoom != "" {
			window["zoomed_block_id"] = w.Zoom
		}
		windows = append(windows, window)
	}
	return M{"session_id": s.ID, "label": s.Label, "clients": d.clients(s.ID), "revision": s.Revision, "active_window_id": s.Active, "windows": windows}
}
func (d *Server) creators() []M {
	result := []M{}
	add := func(name, title, description string, api M, items ...string) {
		flavors := []M{}
		for _, f := range items {
			flavors = append(flavors, M{"name": f, "flavor": name + "." + f, "title": strings.ToUpper(f[:1]) + f[1:], "description": description, "options_schema": M{"type": "object"}})
		}
		result = append(result, M{"host_id": d.HostID, "name": name, "title": title, "description": description, "flavors": flavors, "api": api})
	}
	if !d.opts.noFS {
		add(files, "Files", "Copy files and directories.", fsAPI, "fs")
	}
	add(onboarding, "Onboarding", "Learn the workspace controls.", M{"methods": M{"state": M{}, "set_step": M{}}, "events": M{"step_changed": M{}}}, "onboarding")
	add(terminal, "Terminal", "Run a shell or command in a pseudoterminal.", blockAPI, "shell")
	add(tunnel, "Tunnel", "Forward a loopback service or a Unix socket.", M{"methods": M{"info": M{}}, "events": M{"connection_requested": M{}}}, "dial", "listen")
	return result
}
