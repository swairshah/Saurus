package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"runtime"
	"slices"
	"strings"
	"time"
)

type target struct {
	Kind    string `json:"kind"`
	Session string `json:"session_id,omitempty"`
	Window  string `json:"window_id,omitempty"`
	Block   string `json:"block_id,omitempty"`
	Label   string `json:"label"`
}

func (d *Server) targets(query, scope string, kinds []any) []target {
	var hits []target
	add := func(t target) {
		if len(kinds) > 0 && !slices.Contains(kinds, any(t.Kind)) {
			return
		}
		key := first(t.Block, t.Window, t.Session)
		if query == "*" || query == key || query == t.Label || (len(query) >= 4 && strings.HasSuffix(key, query)) {
			hits = append(hits, t)
		}
	}
	for _, s := range d.Sessions {
		if scope != "" && scope != s.ID && scope != s.Label {
			continue
		}
		add(target{Kind: "session", Session: s.ID, Label: s.Label})
		for _, b := range s.Detached {
			add(target{Kind: "block", Session: s.ID, Block: b.ID, Label: b.Label})
		}
		for _, w := range s.Windows {
			add(target{Kind: "window", Session: s.ID, Window: w.ID, Label: w.Label})
			for _, k := range w.keys() {
				add(target{Kind: "block", Session: s.ID, Window: w.ID, Block: k, Label: d.blocks[k].Label})
			}
		}
	}
	return hits
}
func (d *Server) resolve(q, scope string, kinds ...any) (target, error) {
	hits := d.targets(q, scope, kinds)
	if len(hits) != 1 {
		return target{}, fmt.Errorf("expected one match for %q, got %d", q, len(hits))
	}
	return hits[0], nil
}
func (d *Server) call(peer *Peer, method string, p M) (any, error) {
	if strings.HasPrefix(method, "server.tailscale.") {
		return d.tailCommand(peer, method, p)
	}
	switch method {
	case "saurus.wait":
		return d.waitTarget(peer, p)
	case "client.set_script":
		return d.setScript(peer, p)
	case "client.key":
		if v, ok, e := d.boundKey(peer, p); ok {
			return v, e
		}
	case "server.config_reload":
		return M{"path": configPath()}, d.reload()
	case "client.action", "lua.run":
		return d.action(peer, method, p)
	}
	d.Lock()
	defer d.Unlock()
	key, prev, err := d.lookup(peer.principal(), method, p)
	if err != nil {
		return nil, err
	}
	if prev != nil {
		return json.RawMessage(prev), nil
	}
	v, e := d.request(peer, method, p)
	if e != nil {
		return nil, e
	}
	data, err := json.Marshal(v)
	if err != nil {
		return nil, err
	}
	if key != "" {
		if len(d.receipts) >= 256 {
			d.receipts = d.receipts[1:]
		}
		d.receipts = append(d.receipts, receipt{key, time.Now().Add(5 * time.Minute), data})
	}
	return json.RawMessage(data), nil
}
func (d *Server) client(peer *Peer, key string) *Peer {
	if key != "" {
		for _, p := range d.peers {
			if key == p.ID || key == p.Label {
				return p
			}
		}
		return nil
	}
	if peer != nil && peer.gui {
		return peer
	}
	for _, p := range d.peers {
		if p.gui {
			return p
		}
	}
	return nil
}
func (d *Server) request(peer *Peer, method string, p M) (any, error) {
	ok := M{}
	switch method {
	case "server.pairing.open", "server.pairing.close", "server.pairing.confirm", "server.pairing.reject", "server.pairing.remove":
		return d.pairCommand(peer, method, p)
	case "help.all":
		return d.help(), nil
	case "saurus.subscribe":
		peer.gui = true
		peer.Info["kind"] = "mac"
		peer.Label = str(p, "label")
		peer.send(encoded(d.snapshot()))
		return M{"client_id": peer.ID}, nil
	case "saurus.watch":
		desired := map[string]*Block{}
		for _, v := range list(p, "blocks") {
			k, _ := v.(string)
			if b := d.blocks[k]; b != nil && b.Creator == terminal {
				desired[k] = b
				if peer.watch[k] == nil {
					b.viewers.Add(1)
					peer.send(encoded(M{"type": "replay", "block_id": k, "data": b.snapshot()}))
				}
			}
		}
		for k, b := range peer.watch {
			if desired[k] == nil {
				b.viewers.Add(-1)
			}
		}
		peer.watch = desired
		return ok, nil
	case "saurus.state":
		return d.snapshot(), nil
	case "server.apple.privacy_status":
		exe, _ := os.Executable()
		return M{"responsible_path": exe, "services": services()}, nil
	case "server.apple.grant_file_access":
		return readableFiles(peer, p)
	case "server.version":
		return M{"version": version, "rex_version": version, "platform": runtime.GOOS + "_" + runtime.GOARCH, "api_revision": 41, "api_min_revision": 0, "dirty": false}, nil
	case "server.whoami":
		return M{"principal": M{"id": peer.principal(), "name": os.Getenv("USER")}, "account": M{"login_name": os.Getenv("USER")}}, nil
	case "server.status":
		ts := d.tail.snapshot()
		if peer.remote != nil {
			safe := M{}
			for k, v := range ts {
				if k != "auth_url" {
					safe[k] = v
				}
			}
			ts = safe
		}
		var pair M
		if peer.remote == nil {
			pair = d.pairStatus()
		}
		endpoint := "unix://" + socketPath()
		listeners := []M{{"transport": "unix", "endpoint": endpoint, "primary": true, "addresses": []string{socketPath()}, "admission": "private_socket"}}
		if u := str(obj(ts, "https"), "url"); u != "" {
			listeners = append(listeners, M{"transport": "https", "endpoint": u})
		}
		return M{"name": "saurus", "version": version, "rex_version": version, "api_revision": 41, "api_min_revision": 0, "started_at": d.started, "instance_id": d.instance, "listeners": listeners, "tailscale": ts, "pairing": pair, "host_id": d.HostID, "session_count": len(d.Sessions), "pid": os.Getpid(), "endpoint": endpoint, "config": M{"path": configPath()}, "config_error": d.configError}, nil
	case "server.stop":
		if flag(p, "if_idle", false) && len(d.Sessions) > 0 {
			return nil, fmt.Errorf("sessions still active")
		}
		time.AfterFunc(100*time.Millisecond, func() {
			select {
			case <-d.stop:
			default:
				d.Lock()
				select {
				case <-d.stop:
				default:
					close(d.stop)
				}
				d.Unlock()
			}
		})
		return ok, nil
	case "session.bootstrap":
		return d.bootstrap(peer, p)
	case "session.list", "session.attach_all":
		sessions := []M{}
		for _, s := range d.Sessions {
			sessions = append(sessions, M{"session_id": s.ID, "label": s.Label})
		}
		if method != "session.list" {
			scope := first(str(p, "event_scope"), "session")
			if scope != "all" && scope != "session" {
				return nil, fmt.Errorf("expected all or session event scope")
			}
			peer.scope = scope
		}
		return M{"sessions": sessions}, nil
	case "target.complete":
		return d.complete(p), nil
	case "target.resolve":
		results := []M{}
		for _, v := range list(p, "queries") {
			q, _ := v.(string)
			hits := d.query(q, p)
			r := M{"query": q, "status": "not_found"}
			if len(hits) == 1 {
				r["status"] = "resolved"
				r["target"] = hits[0]
			} else if len(hits) > 1 {
				r["status"] = "ambiguous"
				r["candidates"] = hits
			}
			results = append(results, r)
		}
		return M{"results": results}, nil
	case "hosts.list":
		return M{"hosts": d.Hosts}, nil
	case "hosts.put", "hosts.remove":
		h := obj(p, "host")
		if len(h) == 0 {
			h = p
		}
		label := str(h, "label")
		key := first(str(h, "host_id"), str(h, "id"))
		if method == "hosts.put" {
			addr, err := hostTarget(first(str(h, "address"), str(h, "endpoint")))
			if err != nil || label == "" {
				return nil, fmt.Errorf("expected label and SSH host")
			}
			h = M{"host_id": first(key, id("host")), "address": addr, "label": label}
		}
		d.Hosts = slices.DeleteFunc(d.Hosts, func(v M) bool {
			return (label != "" && str(v, "label") == label) || (key != "" && str(v, "host_id") == key)
		})
		if method == "hosts.put" {
			d.Hosts = append(d.Hosts, h)
		}
		d.event("hosts_changed", M{})
		return h, nil
	case "client.keymap", "client.actions":
		return d.config.meta, nil
	case "client.list", "session.list_clients":
		return M{"clients": d.clients(str(p, "session_id"))}, nil
	case "client.inspect", "client.perform", "client.set_label":
		c := d.client(peer, str(p, "client_id"))
		if method == "client.set_label" {
			if key := str(p, "client_id"); key != "" && key != peer.ID {
				return nil, fmt.Errorf("may only label this client")
			}
			c = peer
		}
		if c == nil {
			return nil, fmt.Errorf("no connected client")
		}
		if method == "client.set_label" {
			c.Label = str(p, "label")
		}
		if method == "client.perform" {
			c.send(encoded(M{"type": "perform", "action": str(p, "action"), "args": obj(p, "args")}))
			return ok, nil
		}
		return c.summary(), nil
	case "client.reply":
		if ch := d.prompts[str(p, "request_id")]; ch != nil {
			select {
			case ch <- p:
			default:
			}
		}
		return ok, nil
	case "client.undo_close":
		if err := d.restoreClose(); err != nil {
			return nil, err
		}
		d.tidy()
		d.event("session_view_changed", M{"session_id": d.Active})
		s := d.session(d.Active)
		if s != nil {
			ok["session_id"] = s.ID
			if w := s.window(s.Active); w != nil {
				ok["window_id"] = w.ID
				ok["block_id"] = w.Focus
			}
		}
		return ok, nil
	case "saurus.forward":
		for len(d.forward) > 0 {
			i := len(d.forward) - 1
			k := d.forward[i]
			d.forward = d.forward[:i]
			if s := d.session(k); s != nil && s.window(k) != nil {
				rest := d.forward
				w := s.window(k)
				d.focus(s, w, k)
				d.forward = rest
				d.event("active_window_changed", M{"session_id": s.ID, "window_id": w.ID, "block_id": k})
				return M{"block_id": k}, nil
			}
		}
		return ok, nil
	case "focus_history.reverse":
		for len(d.history) > 0 {
			last := len(d.history) - 1
			k := d.history[last]
			d.history = d.history[:last]
			if s := d.session(k); s != nil && s.window(k) != nil {
				w := s.window(k)
				if active := d.session(d.Active); active != nil {
					if from := active.window(active.Active); from != nil {
						d.forward = append(d.forward, from.Focus)
					}
				}
				w.Zoom = ""
				w.layer(k).Minimized = false
				d.Active = s.ID
				s.Active = w.ID
				w.Focus = k
				d.event("active_window_changed", M{"session_id": s.ID, "window_id": w.ID, "block_id": k})
				return M{"session_id": s.ID, "window_id": w.ID, "block_id": k, "reversed": true}, nil
			}
		}
		return ok, nil
	case "block_creator.list":
		return M{"creators": d.creators()}, nil
	case "session.create":
		if err := capacity("sessions", d.opts.maxSessions, len(d.Sessions), 1); err != nil {
			return nil, err
		}
		s := &Session{ID: id("session"), Label: first(str(p, "label"), fmt.Sprintf("Session %d", len(d.Sessions)+1)), Windows: []*Window{}}
		specs := list(p, "initial_windows")
		if specs == nil && p["layout"] != nil {
			specs = []any{p}
		}
		if err := capacity("windows", d.opts.maxWindows, 0, len(specs)); err != nil {
			return nil, err
		}
		pending := len(d.blocks)
		for _, item := range specs {
			opts, _ := item.(M)
			size, e := layoutSize(obj(opts, "layout"), 0)
			if e != nil {
				return nil, e
			}
			if e = capacity("panes", d.opts.maxPanes, 0, size); e != nil {
				return nil, e
			}
			if e = capacity("blocks", d.opts.maxBlocks, pending, size); e != nil {
				return nil, e
			}
			pending += size
		}
		windows := []M{}
		for _, spec := range specs {
			opts, _ := spec.(M)
			w, e := d.newWindow(s, opts, "")
			if e != nil {
				for _, old := range s.Windows {
					d.discard(old.keys())
				}
				return nil, e
			}
			windows = append(windows, M{"window_id": w.ID, "block_ids": w.keys(), "revision": 1})
		}
		d.Sessions = append(d.Sessions, s)
		d.Active = s.ID
		d.tidy()
		d.event("session_created", M{"session_id": s.ID, "label": s.Label})
		result := M{"session_id": s.ID, "initial_windows": windows}
		if len(windows) > 0 {
			result["window_id"] = s.Active
			result["block_id"] = s.window(s.Active).Focus
		}
		return result, nil
	}
	sid, wid, key := str(p, "session_id"), str(p, "window_id"), str(p, "block_id")
	if sid != "" && d.session(sid) == nil {
		t, e := d.resolve(sid, "", "session")
		if e != nil {
			return nil, e
		}
		sid = t.Session
	}
	if key != "" && d.session(key) == nil {
		t, e := d.resolve(key, sid, "block")
		if e != nil {
			return nil, e
		}
		key = t.Block
		sid = t.Session
	}
	if wid != "" && d.session(wid) == nil {
		t, e := d.resolve(wid, sid, "window")
		if e != nil {
			return nil, e
		}
		wid = t.Window
		sid = t.Session
	}
	s := d.session(first(sid, key, wid, str(p, "anchor_id"), d.Active))
	if s == nil {
		return nil, fmt.Errorf("no such session; create one with saurus new")
	}
	sid = s.ID
	w := s.window(first(wid, key, str(p, "anchor_id"), str(p, "layer_id"), str(p, "before_block_id"), s.Active))
	detached := s.detached(key)
	if detached == nil && w == nil && (wid != "" || key != "" || str(p, "anchor_id") != "") {
		return nil, fmt.Errorf("target does not belong to session")
	}
	cwd := ""
	if detached != nil {
		cwd = detached.Cwd
		w = nil
	} else if w != nil {
		wid = w.ID
		key = first(key, w.Focus)
		if d.blocks[key] == nil || w.layer(key) == nil {
			return nil, fmt.Errorf("no such block")
		}
		cwd = d.blocks[key].Cwd
	}
	ev := M{"session_id": sid, "window_id": wid, "block_id": key}
	done := func(name string) (any, error) {
		d.tidy()
		if name == "block_created" {
			if block := d.blocks[str(ev, "block_id")]; block != nil {
				ev["creator_name"], ev["flavor"], ev["label"] = block.Creator, block.Flavor, block.Label
			}
		}
		d.event(name, ev)
		if name != "session_view_changed" && d.session(sid) != nil {
			d.event("session_view_changed", M{"session_id": sid})
		}
		ok["revision"] = s.Revision
		return ok, nil
	}
	undo := flag(p, "undoable", flag(p, "undo", false))
	switch method {
	case "session.attach":
		d.attachClient(peer, sid)
		return M{"client_id": peer.ID, "view": d.view(s)}, nil
	case "session.detach":
		if peer.attached[sid] {
			delete(peer.attached, sid)
			d.event("client_disconnected", M{"session_id": sid, "client_id": peer.ID, "principal": peer.summary()["principal"]})
		}
		return ok, nil
	case "session.help":
		return d.help(), nil
	case "session.view":
		return d.view(s), nil
	case "session.new_block":
		if err := capacity("blocks", d.opts.maxBlocks, len(d.blocks), 1); err != nil {
			return nil, err
		}
		if flavor := str(p, "flavor"); flavor == tunnel+".dial" || flavor == tunnel+".listen" {
			b, err := newTunnel(peer, d.HostID, sid, p)
			if err != nil {
				return nil, err
			}
			d.blocks[b.ID] = b
			if b.forward.l != nil {
				go d.acceptForward(b)
			}
			s.Detached = append(s.Detached, b)
			ok["block_id"] = b.ID
			ev["block_id"] = b.ID
			ev["creator_name"], ev["flavor"], ev["label"] = b.Creator, b.Flavor, b.Label
			return done("block_created")
		}
		if str(p, "flavor") == files+".fs" {
			if d.opts.noFS {
				return nil, fmt.Errorf("file transfers disabled")
			}
			b := &Block{ID: id("block"), Placement: "detached", Host: d.HostID, Session: sid, Owner: peer.ID, Creator: files, Flavor: files + ".fs", Cwd: pathAt(home(), str(obj(p, "options"), "working_dir")), Label: str(p, "label")}
			d.blocks[b.ID] = b
			s.Detached = append(s.Detached, b)
			ok["block_id"] = b.ID
			ev["block_id"] = b.ID
			return done("block_created")
		}
		node, e := d.layout(M{"block": p}, cwd, 0)
		if e != nil {
			return nil, e
		}
		b := d.blocks[node.Block]
		b.Session = s.ID
		b.Placement = "detached"
		s.Detached = append(s.Detached, b)
		ok["block_id"] = b.ID
		ev["block_id"] = b.ID
		return done("block_created")
	case "session.own_block", "session.disown_block":
		return d.claim(peer, s, p, method == "session.own_block")
	case "session.list_blocks":
		blocks := append([]*Block{}, s.Detached...)
		for _, win := range s.Windows {
			for _, k := range win.keys() {
				blocks = append(blocks, d.blocks[k])
			}
		}
		return M{"blocks": blocks}, nil
	case "session.new_window":
		win, e := d.newWindow(s, p, cwd)
		if e != nil {
			return nil, e
		}
		if flag(p, "focus", true) {
			d.Active = sid
		}
		ok = M{"window_id": win.ID, "block_ids": win.keys(), "block_id": win.Focus}
		ev["window_id"] = win.ID
		ev["block_id"] = win.Focus
		ev["label"] = win.Label
		return done("window_created")
	case "session.move":
		idx := int(num(p, "index", float64(len(d.Sessions))))
		if before := d.session(str(p, "before_session_id")); before != nil && before != s {
			idx = slices.Index(d.Sessions, before)
			if slices.Index(d.Sessions, s) < idx {
				idx--
			}
		}
		d.Sessions = move(d.Sessions, s, idx)
		return done("session_moved")
	case "session.set_label":
		s.Label = str(p, "label")
		ev["label"] = s.Label
		return done("session_label_changed")
	case "session.destroy":
		if undo {
			d.remember(undoItem{session: s})
		} else {
			d.dropSession(s)
		}
		d.Sessions = remove(d.Sessions, s)
		return done("session_destroyed")
	}
	b := d.blocks[key]
	if b == nil {
		return nil, fmt.Errorf("session has no target block")
	}
	if b.Creator == tunnel {
		if method == tunnel+".info" || method == "block.method" && str(p, "method") == "info" {
			return b.forward.info(), nil
		}
		if method == "session.describe_block" {
			return M{"block": b, "session_id": sid, "api": M{"methods": M{"info": M{}}}}, nil
		}
		if method != "block.close" && method != "data.connect" {
			return nil, fmt.Errorf("unsupported tunnel operation")
		}
	}
	if b.Creator == onboarding {
		if method == "session.describe_block" {
			return M{"block": b, "session_id": sid, "api": M{"methods": M{"state": M{}, "set_step": M{}}}}, nil
		}
		if method == "block.method" || strings.HasPrefix(method, onboarding+".") {
			name := str(p, "method")
			if method != "block.method" {
				name = strings.TrimPrefix(method, onboarding+".")
			}
			if name == "set_step" {
				step := str(obj(p, "args"), "step")
				if len(step) > 128 {
					return nil, fmt.Errorf("invalid step")
				}
				if step != b.Step {
					b.Step = step
					b.Generation++
					ev["step"] = step
					ev["generation"] = b.Generation
					d.event("onboarding.step_changed", ev)
				}
			} else if name != "state" {
				return nil, fmt.Errorf("unknown onboarding method")
			}
			return M{"step": b.Step, "generation": b.Generation}, nil
		}
		if method == "client.key" || method == "block.event" || strings.HasPrefix(method, terminal+".") {
			return nil, fmt.Errorf("not a terminal")
		}
	}
	if b.Creator == files {
		if b.Owner != peer.ID {
			return nil, fmt.Errorf("file block belongs to another connection")
		}
		name := str(p, "method")
		if strings.HasPrefix(method, files+".") {
			name = strings.TrimPrefix(method, files+".")
		}
		if name == "download_begin" || name == "upload_begin" {
			return d.prepare(peer, b, name, obj(p, "args"))
		}
		if method == "session.describe_block" {
			return M{"block": b, "api": fsAPI}, nil
		}
		if method != "block.close" {
			return nil, fmt.Errorf("unsupported file block operation")
		}
	}
	if method == "data.connect" {
		return d.ticketFor(peer, b, p)
	}
	if method == "client.key" {
		key := obj(p, "key")
		if str(key, "action") == "release" {
			return M{"handled": true}, nil
		}
		name := strings.TrimPrefix(strings.TrimPrefix(str(key, "key"), "key_"), "arrow_")
		if strings.Contains(str(key, "mods"), "ctrl") {
			name = "ctrl+" + name
		}
		return M{"handled": true}, b.write([]byte(first(str(key, "text"), keyBytes(name))))
	}
	if strings.HasPrefix(method, terminal+".") || method == "block.method" || method == "block.event" {
		name := strings.TrimPrefix(method, terminal+".")
		if method == "block.method" {
			name = str(p, "method")
		}
		args := obj(p, "args")
		if method == "block.event" {
			args = obj(p, "event")
		}
		return d.terminalMethod(peer, b, name, args)
	}
	switch method {
	case "session.describe_block":
		return M{"block": b, "window_id": wid, "session_id": sid, "api": blockAPI}, nil
	case "session.set_block_label":
		b.Label = str(p, "label")
		ev["label"] = b.Label
		return done("block_label_changed")
	}
	if detached != nil {
		switch method {
		case "block.close":
			ev["creator_name"], ev["flavor"], ev["label"], ev["reason"] = b.Creator, b.Flavor, b.Label, "request"
			s.Detached = remove(s.Detached, b)
			d.discard([]string{key})
			return done("block_closed")
		case "session.move_block":
			anchor := str(p, "anchor_block_id")
			w = s.window(anchor)
			if w == nil || d.blocks[anchor] == nil {
				return nil, fmt.Errorf("invalid anchor")
			}
			if err := capacity("panes", d.opts.maxPanes, len(w.keys()), 1); err != nil {
				return nil, err
			}
			w.layer(anchor).Root.find(anchor).split(p, &Node{Block: key})
			s.Detached = remove(s.Detached, b)
			d.focus(s, w, key)
			return done("session_view_changed")
		}
		return nil, fmt.Errorf("block is detached")
	}
	if w == nil {
		return nil, fmt.Errorf("session has no window")
	}
	l := w.layer(key)
	switch method {
	case "saurus.move_to_tab":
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
			dest = &Window{ID: id("window"), Focus: key, Layers: []*Layer{layer(&Node{Block: key}, false)}}
			s.Windows = append(s.Windows, dest)
		} else {
			dest.layer(dest.Focus).Root.find(dest.Focus).split(p, &Node{Block: key})
			dest.Zoom = ""
		}
		d.focus(s, dest, key)
		ev["window_id"] = dest.ID
		ok["window_id"] = dest.ID
		return done("session_view_changed")
	case "session.detach_block":
		s.detach(w, b)
		return done("session_view_changed")
	case "session.set_window_label":
		w.Label = str(p, "label")
		ev["label"] = w.Label
		return done("window_label_changed")

	case "session.close_window":
		d.closeWindow(s, w, undo, flag(p, "keep_session", false))
		return done("window_closed")
	case "block.close":
		ev = closedEvent(s.ID, b, "request")
		ev["window_id"] = w.ID
		d.closeBlock(s, w, key, undo, flag(p, "keep_session", false))
		return done("block_closed")
	case "session.focus_next_window", "session.focus_previous_window":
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
		fallthrough
	case "session.focus_window", "session.focus_block":
		d.focus(s, w, key)
		ev["window_id"] = w.ID
		ev["block_id"] = key
		return done("active_window_changed")
	case "session.focus_next_pane", "session.focus_previous_pane", "session.focus_direction":
		keys := w.keys()
		delta := 1
		if strings.Contains(method, "previous") {
			delta = -1
		}
		idx := slices.Index(keys, key) + delta
		if method != "session.focus_direction" && (idx < 0 || idx >= len(keys)) && !flag(p, "wrap", false) {
			return M{"revision": s.Revision}, nil
		}
		next := keys[(idx+len(keys))%len(keys)]
		if method == "session.focus_direction" {
			next = w.nearest(key, str(p, "direction"))
			if next == "" && flag(p, "wrap", false) {
				rev := map[string]string{"up": "down", "left": "right", "right": "left", "down": "up"}[str(p, "direction")]
				for cur := key; rev != ""; {
					cur = w.nearest(cur, rev)
					if cur == "" {
						break
					}
					next = cur
				}
			}
			if next == "" {
				return ok, nil
			}
		}
		d.focus(s, w, next)
		ev["block_id"] = next
		return done("session_view_changed")
	case "session.move_window", "session.transfer_window":
		dest := s
		if to := str(p, "to_session_id"); to != "" {
			dest = d.session(to)
			if dest == nil {
				return nil, fmt.Errorf("unknown destination")
			}
		}
		if dest != s {
			if err := capacity("windows", d.opts.maxWindows, len(dest.Windows), 1); err != nil {
				return nil, err
			}
		}
		s.Windows = remove(s.Windows, w)
		i := int(num(p, "index", float64(len(dest.Windows))))
		if v := dest.window(str(p, "before_window_id")); v != nil {
			i = slices.Index(dest.Windows, v)
		}
		dest.Windows = slices.Insert(dest.Windows, max(0, min(i, len(dest.Windows))), w)
		if method == "session.move_window" || flag(p, "focus", false) || len(dest.Windows) == 1 {
			d.focus(dest, w, key)
		}
		if dest != s {
			dest.Revision++
			ok["to_revision"] = dest.Revision
		}
		if len(s.Windows) == 0 && len(s.Detached) == 0 {
			d.Sessions = remove(d.Sessions, s)
		}
		return done("session_view_changed")
	case "session.new_split", "session.new_layer":
		anchor := first(str(p, "anchor_id"), key)
		parent := w.layer(anchor)
		if parent == nil {
			return nil, fmt.Errorf("unknown anchor")
		}
		if err := d.allowLayout(len(w.keys()), obj(p, "layout")); err != nil {
			return nil, err
		}
		node, e := d.layout(obj(p, "layout"), cwd, 0)
		if e != nil {
			return nil, e
		}
		if method == "session.new_layer" {
			newLayer := layer(node, true)
			newLayer.setBounds(p)
			w.Layers = append(w.Layers, newLayer)
			ok["layer_id"] = newLayer.ID
		} else {
			a := parent.Root.find(anchor)
			a.split(p, node)
			ok["anchor_id"] = anchor
			ok["split_ids"] = []string{a.ID}
		}
		w.Zoom = ""
		ids := node.leaves()
		if flag(p, "focus", false) {
			d.focus(s, w, ids[0])
		}
		ok["block_ids"] = ids
		ok["block_id"] = ids[0]
		ev["block_id"] = ids[0]
		return done("block_created")
	case "session.zoom_block":
		if flag(p, "zoom", flag(p, "zoomed", w.Zoom != key)) {
			w.Zoom = key
		} else {
			w.Zoom = ""
		}
		d.focus(s, w, key)
		ok["block_id"] = key
		ok["zoomed"] = w.Zoom != ""
		return done("session_view_changed")
	case "session.resize_pane":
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
		split.Ratio = clamp(num(p, "ratio", split.Ratio+num(p, "delta", 0)), .05, .95)
		return done("session_view_changed")
	case "session.swap_blocks", "session.move_block":
		other := first(str(p, "other_block_id"), str(p, "anchor_block_id"), w.nearest(key, str(p, "toward")))
		dest := s.window(other)
		if dest == nil || other == key || d.blocks[other] == nil {
			return nil, fmt.Errorf("invalid destination")
		}
		a := l.Root.find(key)
		z := dest.layer(other).Root.find(other)
		if method == "session.swap_blocks" {
			if w != dest {
				w.Zoom = ""
				dest.Zoom = ""
			}
			a.Block, z.Block = z.Block, a.Block
		} else {
			if dest != w {
				if err := capacity("panes", d.opts.maxPanes, len(dest.keys()), 1); err != nil {
					return nil, err
				}
			}
			l.Root = l.Root.cut(key)
			if l.Root == nil {
				w.Layers = remove(w.Layers, l)
			}
			if len(w.Layers) == 0 {
				s.Windows = remove(s.Windows, w)
			}
			z.split(p, a)
		}
		d.focus(s, dest, key)
		return done("session_view_changed")
	case "session.float_block":
		if len(l.Root.leaves()) == 1 {
			return nil, fmt.Errorf("split the pane before floating it")
		}
		n := l.Root.find(key)
		l.Root = l.Root.cut(key)
		f := layer(n, true)
		f.setBounds(p)
		w.Layers = append(w.Layers, f)
		w.Zoom = ""
		ok["layer_id"] = f.ID
		return done("session_view_changed")
	case "session.resize_layer", "session.set_layer_state", "session.raise_layer", "session.lower_layer", "session.close_layer":
		if k := str(p, "layer_id"); k != "" {
			l = w.layer(k)
		}
		if l == nil || l.Kind != "floating" {
			return nil, fmt.Errorf("no floating layer")
		}
		switch method {
		case "session.resize_layer":
			l.setBounds(p)
		case "session.set_layer_state":
			l.Minimized = flag(p, "minimized", str(p, "state") == "minimized")
			if l.Minimized {
				w.Focus = w.Layers[0].Root.leaves()[0]
			} else {
				w.Focus = l.Root.leaves()[0]
			}
		case "session.raise_layer", "session.lower_layer":
			raising := method == "session.raise_layer"
			idx := 1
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
			if len(w.Layers) == 1 {
				d.closeWindow(s, w, false)
			} else {
				d.discard(l.Root.leaves())
				w.Layers = remove(w.Layers, l)
			}
		}
		return done("session_view_changed")
	default:
		return nil, fmt.Errorf("unknown method %q", method)
	}
}
func (l *Layer) setBounds(p M) {
	if a := list(p, "bounds"); len(a) == 4 {
		for i, v := range a {
			if f, ok := v.(float64); ok {
				l.Bounds[i] = f
			}
		}
	}
	for i := 0; i < 2; i++ {
		l.Bounds[i+2] = clamp(l.Bounds[i+2], .14, 1)
		l.Bounds[i] = clamp(l.Bounds[i], 0, 1-l.Bounds[i+2])
	}
}
func (d *Server) terminalMethod(peer *Peer, b *Block, name string, a M) (any, error) {
	switch name {
	case "clipboard_read":
		return b.clipboardRead(a)
	case "ports":
		return b.listeningPorts(), nil
	case "set_theme":
		t, e := parseTheme(a)
		if e != nil {
			return nil, e
		}
		b.themes[peer.ID] = t
		if b.Owner == "" || b.Owner == peer.ID {
			b.applyTheme(t)
		}
		return M{}, nil
	case "upload_begin", "download_begin":
		return d.prepare(peer, b, name, a)
	case "pwd":
		return M{"pwd": b.Cwd, "owner": b.Owner}, nil
	case "title":
		return M{"title": b.Title, "owner": b.Owner}, nil
	case "size":
		v := M{"cols": b.Cols, "columns": b.Cols, "rows": b.Rows, "owner": b.Owner, "cell_width_px": b.cellWidth, "cell_height_px": b.cellHeight}
		if sz, ok := b.desired[peer.ID]; ok {
			v["desired"] = M{"columns": sz[0], "rows": sz[1]}
		}
		return v, nil
	case "modes":
		return b.modes(), nil
	case "input_mode":
		return b.inputMode()
	case "blob_read":
		return b.readBlob(a)
	case "process":
		return b.process(), nil
	case "program_resume_records":
		return b.resumeRecords(), nil
	case "program_status":
		records := []M{}
		for id, r := range b.records {
			copy := M{}
			for k, v := range r {
				copy[k] = v
			}
			for {
				if app := str(b.records[id], "app"); app != "" {
					copy["effective_app"] = app
					break
				}
				if id == "" {
					break
				}
				if i := strings.LastIndexByte(id, '/'); i >= 0 {
					id = id[:i]
				} else {
					id = ""
				}
			}
			records = append(records, copy)
		}
		return M{"records": records}, nil
	case "format":
		text := b.format(str(a, "format") == "vt", flag(a, "active", false) || str(obj(obj(a, "area"), "from"), "tag") == "active")
		if str(a, "format") == "html" {
			if data := b.ghost.render(2); data != nil {
				text = string(data)
			}
		}
		if flag(a, "trim", false) {
			text = strings.TrimRight(text, " \t\r\n")
		}
		return b.capture(text, a)
	case "list_dir":
		return b.listDir(a)
	case "resize":
		cols, rows := int(num(a, "cols", num(a, "columns", 80))), int(num(a, "rows", 24))
		if cols < 1 || rows < 1 || cols > 1024 || rows > 512 {
			return nil, fmt.Errorf("invalid terminal size")
		}
		b.desired[peer.ID] = [2]int{cols, rows}
		if b.Owner != "" && b.Owner != peer.ID {
			return M{"applied": false}, nil
		}
		b.cellWidth = int(num(a, "cell_width_px", 0))
		b.cellHeight = int(num(a, "cell_height_px", 0))
		return M{"applied": true}, d.resizeTerminal(b, cols, rows, peer)
	case "clear", "reset":
		seq := "\x1b[2J\x1b[3J\x1b[H"
		if name == "reset" {
			seq = "\x1bc"
			b.status("state=clear")
		}
		b.ghost.write([]byte(seq))
		b.vt.WriteString(seq)
		b.vt.ClearScrollback()
		d.output(b, []byte(seq))
		return M{}, nil
	case "write", "input", "block.event":
		text := first(str(a, "data"), str(a, "text"))
		if raw := str(a, "base64"); raw != "" {
			v, e := base64.StdEncoding.DecodeString(raw)
			if e != nil {
				return nil, e
			}
			text = string(v)
		}
		if name == "block.event" {
			payload := obj(a, "payload")
			text = first(str(payload, "text"), text, keyBytes(str(payload, "key")))
		}
		for _, part := range list(a, "parts") {
			part, _ := part.(M)
			text += first(str(part, "text"), str(part, "paste"), keyBytes(str(part, "key")))
		}
		return M{"bytes": len(text), "bytes_written": len(text)}, b.write([]byte(text))
	}
	return nil, fmt.Errorf("unknown terminal method %q", name)
}
