package main

import (
	"maps"
	"slices"
	"strings"
	"time"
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
	if name == "hosts_changed" || p.scope == "all" || p.attached[str(data, "session_id")] {
		return true
	}
	return p.scope == "session" && (name == "session_created" || name == "session_destroyed" || name == "session_moved" || name == "session_label_changed" || name == "session_state_changed")
}

// Only the public client fields belong in presence events and inspections.
// Keep the label in one place so clearing it cannot expose an old hello label.
func (p *Peer) readClientInfo(client M) {
	p.Label = initialClientLabel(str(client, "label"))
	p.Info = M{}
	for _, k := range []string{"kind", "platform", "name", "version"} {
		value := str(client, k)
		if value == "" {
			continue
		}
		switch k {
		case "kind":
			switch value {
			case "app", "cli", "agent":
			default:
				value = "other"
			}
		case "platform":
			switch value {
			case "macos", "ios", "linux", "windows", "web", "freebsd":
			default:
				value = "other"
			}
		}
		p.Info[k] = value
	}
}

func (p *Peer) summary() M {
	info := maps.Clone(p.Info)
	if info == nil {
		info = M{}
	}
	if p.gui {
		info["kind"] = "app"
		info["name"] = "Saurus"
	}
	v := M{"client_id": p.ID, "principal": p.identity(), "connection_state": "connected", "connected_at": p.joined}
	if p.Label != "" {
		info["label"] = p.Label
	}
	if len(info) > 0 {
		v["info"] = info
	}
	if len(p.attached) > 0 {
		ids := []string{}
		for k, attached := range p.attached {
			if attached {
				ids = append(ids, k)
			}
		}
		slices.Sort(ids)
		v["session_ids"] = ids
	}
	return v
}

// A native desktop receives the whole session tree through one subscription.
// Report those sessions to observers without creating explicit attachments,
// which would also subscribe it to duplicate events and affect data tickets.
func (d *Server) clientSummary(p *Peer) M {
	row := p.summary()
	if !p.gui {
		return row
	}
	delete(row, "session_ids")
	if len(d.Sessions) != 0 {
		ids := make([]string, len(d.Sessions))
		for i, s := range d.Sessions {
			ids[i] = s.ID
		}
		slices.Sort(ids)
		row["session_ids"] = ids
	}
	return row
}

func (d *Server) clients(sid string) []M {
	result := []M{}
	for _, p := range d.peers {
		if sid == "" || p.attached[sid] || p.gui && slices.ContainsFunc(d.Sessions, func(s *Session) bool { return s.ID == sid }) {
			result = append(result, d.clientSummary(p))
		}
	}
	for _, old := range d.lost {
		ids, _ := old.summary["session_ids"].([]string)
		if sid == "" || old.attached[sid] || slices.Contains(ids, sid) {
			result = append(result, maps.Clone(old.summary))
		}
	}
	slices.SortStableFunc(result, func(a, b M) int { return a["connected_at"].(time.Time).Compare(b["connected_at"].(time.Time)) })
	return result
}

// The public API exposes placement on block records. In a view the
// containing session, window and layer already identify the placement.
// Live PTY details are available through terminal methods and desktop state.
func publicBlock(b *Block, placement bool) M {
	row := M{"block_id": b.ID, "label": b.Label, "creator_name": b.Creator, "flavor": b.Flavor, "host_id": b.Host}
	if b.Owner != "" {
		row["owner"] = b.Owner
	}
	if placement {
		row["placement"] = b.Placement
		if b.Window != "" {
			row["window_id"] = b.Window
		}
		if b.Layer != "" {
			row["layer_id"] = b.Layer
		}
	}
	return row
}

func publicBlocks(blocks []*Block, placement bool) []M {
	rows := make([]M, 0, len(blocks))
	for _, b := range blocks {
		rows = append(rows, publicBlock(b, placement))
	}
	return rows
}

func (d *Server) view(s *Session) M {
	windows := []M{}
	for _, w := range s.Windows {
		layers := []M{}
		if len(w.Layers) != 0 && w.Layers[0].Kind == "floating" {
			layers = append(layers, M{"layer_id": w.tiledID, "kind": "tiled",
				"bounds": Rect{0, 0, 1, 1}, "layout": nil, "blocks": []M{}})
		}
		for _, l := range w.Layers {
			layer := M{"layer_id": l.ID, "kind": l.Kind, "bounds": l.Bounds, "layout": publicLayout(l.Root), "blocks": publicBlocks(l.Blocks, false)}
			if l.Minimized {
				layer["state"] = "minimized"
			}
			layers = append(layers, layer)
		}
		window := M{"window_id": w.ID, "label": w.Label, "focused_block_id": w.Focus, "layers": layers}
		if w.Zoom != "" {
			window["zoomed_block_id"] = w.Zoom
		}
		if w.TiledZoom != "" {
			window["tiled_zoomed_block_id"] = w.TiledZoom
		}
		windows = append(windows, window)
	}
	view := M{"session_id": s.ID, "label": s.Label, "revision": s.Revision}
	// An empty string is not a valid window ID for the Rex client.
	if s.Active != "" {
		view["active_window_id"] = s.Active
	}
	if len(windows) > 0 {
		view["windows"] = windows
	}
	return view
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
	add(audio, "Audio", "Exchange raw PCM audio with a program in this session.", audioAPI, "microphone", "speaker")
	if !d.opts.noFS {
		add(files, "Files", "Copy files and directories.", fsAPI, "fs")
	}
	add(onboarding, "Onboarding", "Set up appearance and integrations.", onboardingAPI, "onboarding")
	result[len(result)-1]["flavors"].([]M)[0]["options_schema"] = onboardingOptions
	add(terminal, "Terminal", "Run a shell or command in a pseudoterminal.", blockAPI, "shell")
	add(tunnel, "Tunnel", "Forward a loopback service or a Unix socket.", tunnelAPI, "dial", "listen")
	return append(result, d.pluginCatalog()...)
}
