package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"runtime"
	"runtime/debug"
	"slices"
	"strings"
	"time"
)

// Supplied by the packager. The date of the source commit isn't a build date.
var buildTimestamp string

func versionInfo() M {
	info, _ := debug.ReadBuildInfo()
	return serverBuild(info, buildTimestamp)
}

func serverBuild(info *debug.BuildInfo, timestamp string) M {
	result := M{"rex_version": version, "platform": runtime.GOOS + "_" + runtime.GOARCH, "api_revision": 41, "api_min_revision": 0, "dirty": false}
	if _, err := time.Parse(time.RFC3339, timestamp); err == nil {
		result["built_at"] = timestamp
	}
	if info != nil {
		for _, s := range info.Settings {
			switch s.Key {
			case "vcs.revision":
				result["commit"] = s.Value
			case "vcs.modified":
				result["dirty"] = s.Value == "true"
			}
		}
	}
	return result
}

type target struct {
	Kind    string `json:"kind"`
	Session string `json:"session_id,omitempty"`
	Window  string `json:"window_id,omitempty"`
	Layer   string `json:"layer_id,omitempty"`
	Ordinal int    `json:"ordinal,omitempty"`
	Block   string `json:"block_id,omitempty"`
	Client  string `json:"client_id,omitempty"`
	Where   string `json:"where,omitempty"`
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
		for i, w := range s.Windows {
			add(target{Kind: "window", Session: s.ID, Window: w.ID, Label: w.Label, Ordinal: i + 1})
			for _, l := range w.Layers {
				for _, k := range l.Root.leaves() {
					add(target{Kind: "block", Session: s.ID, Window: w.ID, Layer: l.ID, Block: k, Label: d.blocks[k].Label})
				}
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
func missingMethod(method string) error {
	return &requestError{"method_not_found", fmt.Sprintf("netapi: no handler for method %q", method), 404}
}

func (d *Server) call(peer *Peer, method string, p M) (any, error) {
	if peer != nil && peer.remote != nil && localMethod(method) {
		return nil, &requestError{"forbidden", method + " requires the local server socket", 403}
	}
	if strings.HasPrefix(method, "server.tailscale.") || method == "saurus.tailnet.policy" {
		return d.tailCommand(peer, method, p)
	}
	switch method {
	case "client.perform":
		return d.beginPerform(peer, p).wait()
	case "saurus.agent_resume":
		return d.agentResume(peer, p)
	case "saurus.rexd":
		return d.automation.control(peer, str(p, "operation"))
	case "saurus.wait":
		return d.waitTarget(peer, p)
	case "client.set_script":
		return d.setScript(peer, p)
	case "client.key":
		if v, ok, e := d.boundKey(peer, p); ok {
			return v, e
		}
	case "server.plugin_restart":
		name := str(p, "name")
		if name == "" {
			return nil, badRequest("name is required")
		}
		if err := d.syncPlugins(name, false); err != nil {
			return nil, err
		}
		d.Lock()
		defer d.Unlock()
		if current := d.plugins[name]; current != nil {
			return current.status(), nil
		}
		return nil, pluginOffline()
	case "server.config_reload":
		if err := d.reload(); err != nil {
			return nil, err
		}
		d.Lock()
		defer d.Unlock()
		result := M{"generation": d.config.configVersion["generation"], "diagnostics": d.config.diagnostics}
		if peer.gui || peer.revision == 0 {
			result["path"] = configPath()
		}
		return result, nil
	case "client.action", "lua.run":
		return d.action(peer, method, p)
	}
	// Identify an unknown method even when there is no active session.
	// Creator-qualified block methods have their own dispatch below.
	if _, known := controlMethods[method]; !known && method != "client.actions" &&
		(strings.HasPrefix(method, "session.") || strings.HasPrefix(method, "client.")) && !blockOperation(method) {
		return nil, missingMethod(method)
	}
	d.Lock()
	defer d.Unlock()
	// Once a stream has subscribed, it uses the public session API. The
	// native CLI still has one-shot commands using labels before attaching.
	if peer != nil && peer.revision > 0 && !peer.gui &&
		(peer.attached != nil || peer.scope != "" || blockOperation(method)) {
		if err := validateControlTarget(method, p); err != nil {
			return nil, err
		}
	}
	// Check the stream before consulting idempotency receipts. The native CLI
	// also has shorthand commands with no session or with an unresolved label.
	if sid := str(p, "session_id"); peer != nil && !peer.gui && peer.revision > 0 && strings.HasPrefix(sid, "session:") {
		// list_clients validates and canonicalizes its required ID before
		// checking the stream, including on the first request.
		scoped := peer.attached != nil && method != "session.list_clients" && strings.HasPrefix(method, "session.") &&
			method != "session.attach" && method != "session.bootstrap" && method != "session.attach_all"
		if scoped || blockOperation(method) {
			if err := peer.requireSession(sid); err != nil {
				return nil, err
			}
		}
	}
	key, prev, err := d.lookup(peer.principal(), method, p)
	if err != nil {
		return nil, err
	}
	if prev != nil {
		return peer.sessionReply(method, prev)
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
	return peer.sessionReply(method, data)
}

// Desktop actions and Lua use the focused ID shortcuts. The public API
// returns IDs in layout order. Project after lookup so a retried creation
// keeps the same IDs even when the two clients use different interfaces.
func (p *Peer) sessionReply(method string, data json.RawMessage) (any, error) {
	if p != nil && !p.gui && p.revision > 0 {
		switch method {
		case "session.create", "session.new_window", "session.new_layer", "session.new_split":
			var result M
			if err := json.Unmarshal(data, &result); err != nil {
				return nil, err
			}
			delete(result, "block_id")
			if method == "session.create" {
				delete(result, "window_id")
			}
			return result, nil
		}
	}
	return data, nil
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
	if peer != nil && peer.revision > 0 && !peer.gui {
		if err := validateLayoutInput(method, p); err != nil {
			return nil, err
		}
	}
	ok := M{}
	switch method {
	case "saurus.close_empty_session":
		// Validate and remove under the same server lock. A different
		// window may already have reused this session since the snapshot.
		sid := str(p, "session_id")
		s := d.session(sid)
		if peer == nil || !peer.gui || sid == "" || s == nil || s.ID != sid ||
			num(p, "revision", -1) != float64(s.Revision) || len(s.Windows) != 0 || len(s.Detached) != 0 {
			return ok, nil
		}
		// A different desktop may have kept the final window for Undo.
		// Destroying its parent would also discard that desktop's shell.
		if slices.ContainsFunc(d.undo, func(item undoItem) bool { return item.session == s }) {
			return ok, nil
		}
		return d.request(peer, "session.destroy", M{"session_id": sid})
	case "saurus.plugins":
		return M{"plugins": d.pluginStatus()}, nil
	case "saurus.origins":
		return d.changeOrigin(peer, p)
	case "server.pairing.open", "server.pairing.close", "server.pairing.confirm", "server.pairing.reject", "server.pairing.remove":
		return d.pairCommand(peer, method, p)
	case "help.all":
		return d.help(), nil
	case "saurus.control":
		peer.disableControl = !flag(p, "enabled", true)
		return ok, nil
	case "saurus.subscribe":
		peer.disableControl = !flag(p, "remote_control", true)
		peer.terminalFrames = num(p, "terminal_frames", 0) == 1
		peer.gui = true
		peer.notices = flag(p, "terminal_notifications", false)
		peer.selectExpiry = flag(p, "selection_expiry", false)
		peer.actionReplies = flag(p, "action_replies", false)
		peer.offerPreviews = flag(p, "completion_previews", false)
		if offered := asMaps(p, "actions"); len(offered) > 0 {
			peer.offerActions(offered)
		}
		if label := initialClientLabel(str(p, "label")); peer.Label != label {
			peer.Label = label
			d.event("client_changed", M{"client": peer.summary()})
		}
		for _, s := range d.Sessions {
			d.joinSession(peer, s.ID, true)
		}
		peer.restoreSession, peer.restoreFrom = str(p, "preferred_session_id"), d.Active
		peer.subscribeDesktop(d, flag(p, "state_deltas", false))
		return M{"client_id": peer.ID}, nil
	case "saurus.watch":
		// Apply AppKit's first real measurements under the same lock as
		// the grid handoff and snapshot. Old clients resize separately.
		if err := d.measureWatchedPanes(peer, p); err != nil {
			return nil, err
		}
		changes := ownershipChanges{}
		desired := map[string]*Block{}
		selected := str(p, "prefetch_session_id")
		taking := list(p, "take_blocks")
		deferBackground := flag(p, "defer_background", false)
		preview := str(p, "completion_preview")
		background := backgroundPanes{}
		for _, v := range list(p, "blocks") {
			k, _ := v.(string)
			if b := d.blocks[k]; b != nil && !b.held && b.Creator == terminal && desired[k] == nil {
				desired[k] = b
				// Switching tabs selects the whole visible split. Other
				// activations only need to take a full-screen program's grid.
				size := b.desired[peer.ID]
				tab := b.Session == selected && size.measured() && slices.Contains(taking, any(k))
				take := b.Owner != peer.ID && (tab || k == str(p, "interactive") &&
					size.cols > 0 && size.rows > 0 && b.alternateScreen())
				reset := peer.watch[k] != b || take
				if reset {
					d.setOwnership(peer, b, true, !take, changes)
				}
				background.watch(peer, b, selected, reset, deferBackground, preview)
			}
		}
		for k, b := range peer.watch {
			if desired[k] == nil {
				if d.blocks[k] == b {
					d.setOwnership(peer, b, false, false, changes)
				}
			}
		}
		peer.watch, peer.background = desired, background
		peer.notifyPaused = flag(p, "notify_paused", false)
		peer.watchUnopened(selected)
		peer.updateResponders(list(p, "visible_blocks"))
		changes.publish(d)
		return ok, nil
	case "saurus.selection":
		d.desktopSelection(peer, p)
		return ok, nil
	case "saurus.state":
		return d.desktopState(d.desktopSession(peer)), nil
	case "server.apple.privacy_status":
		exe, _ := os.Executable()
		return M{"responsible_path": exe, "services": services()}, nil
	case "server.apple.grant_file_access":
		return readableFiles(peer, p)
	case "server.version":
		return versionInfo(), nil
	case "server.whoami":
		return M{"principal": peer.identity(), "account": accountName()}, nil
	case "server.status", "saurus.status":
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
		var pair, origins M
		if peer.remote == nil {
			origins = d.originStatus()
			pair = d.pairStatus()
		}
		endpoint := "unix://" + socketPath()
		listeners := []M{{"transport": "unix", "endpoint": endpoint, "primary": true, "addresses": []string{socketPath()}, "admission": "peer_credentials"}}
		if u := str(obj(ts, "https"), "url"); u != "" {
			listeners = append(listeners, M{"transport": "https", "endpoint": u})
		}
		status := M{"api_revision": 41, "api_min_revision": 0, "started_at": d.started, "instance_id": d.instance, "listeners": listeners, "tailscale": ts, "host_id": d.HostID, "session_count": len(d.Sessions), "exit_empty": d.opts.exitEmpty, "pid": os.Getpid(), "config": fields(d.config.configVersion, "generation hash")}
		if pair != nil {
			status["pairing"] = pair
		}
		if method == "saurus.status" && peer.remote == nil {
			if peer.local != nil && peer.origin == "" {
				status["program_restore"] = d.restorePreview()
			}
			if len(d.plugins) > 0 {
				status["plugins"] = d.pluginStatus()
			}
			status["name"] = "saurus"
			status["version"] = version
			status["rex_version"] = version
			status["websocket_origins"] = origins
			status["endpoint"] = endpoint
			status["config"] = d.config.configVersion
			status["config_error"] = d.configError
		}
		return status, nil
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
			scope := str(p, "event_scope")
			if scope != "all" && scope != "session" {
				return nil, badRequest("expected all or session event scope")
			}
			peer.scope = scope
		}
		return M{"sessions": sessions}, nil
	case "target.complete", "target.resolve":
		return d.targetRequest(method, p)
	case "hosts.list", "hosts.put", "hosts.remove":
		return d.hostRequest(method, p)
	case "client.keymap":
		return d.keymap(peer, p)
	case "saurus.keymap":
		result := maps.Clone(d.config.meta)
		result["config"] = d.config.configVersion
		return result, nil
	case "client.actions":
		return d.config.meta, nil
	case "client.list", "session.list_clients":
		participants := method == "session.list_clients"
		sid, err := requestSessionID(method, p)
		if err != nil {
			return nil, err
		}
		if participants {
			if s := d.session(sid); s == nil || s.ID != sid {
				return nil, &requestError{"session_not_found", "session " + sid + " not found", 404}
			}
			if err := peer.requireSession(sid); err != nil {
				return nil, err
			}
		} else if _, ok := p["kinds"].([]any); p["kinds"] != nil && !ok {
			return nil, badRequest("client.list: kinds must be an array")
		}
		clients := d.clients(sid, participants)
		if kinds := list(p, "kinds"); !participants && len(kinds) > 0 {
			clients = slices.DeleteFunc(clients, func(c M) bool {
				kind := str(obj(c, "info"), "kind")
				return !slices.Contains(kinds, any(kind))
			})
		}
		return M{"clients": clients}, nil
	case "client.inspect":
		if p["client_id"] == nil {
			return nil, badRequest("decoding client.inspect input: client_id is required")
		}
		key, err := canonicalTargetID(method, "client", str(p, "client_id"))
		if err != nil {
			return nil, err
		}
		return d.inspectClient(key)
	case "client.set_label":
		if key := str(p, "client_id"); key != "" && key != peer.ID {
			return nil, badRequest("may only label this client")
		}
		label, err := clientLabel(p["label"])
		if err != nil {
			return nil, err
		}
		if peer.Label != label {
			peer.Label = label
			d.event("client_changed", M{"client": peer.summary()})
		}
		return M{}, nil
	case "client.reply":
		return d.reply(peer, p)
	case "client.undo_close":
		if id := str(p, "client_id"); id != "" && id != peer.ID {
			return nil, badRequest("may only undo this client’s closes")
		}
		if err := d.restoreClose(peer); err != nil {
			return nil, err
		}
		s := d.session(d.Active)
		if s != nil {
			ok["session_id"] = s.ID
			if w := s.window(s.Active); w != nil {
				ok["window_id"] = w.ID
				ok["block_id"] = w.Focus
			}
		}
		return ok, nil
	case "focus_history.reverse":
		return d.previousFocus(peer, p)
	case "block_creator.list":
		return M{"creators": d.creators()}, nil
	case "session.create":
		if err := capacity("sessions", d.opts.maxSessions, len(d.Sessions), 1); err != nil {
			return nil, err
		}
		label, err := normalizedLabel(p, "label")
		if err != nil {
			return nil, err
		}
		sessionID := d.freshSessionID()
		s := &Session{ID: sessionID, Label: first(label, defaultSessionName(sessionID)), Windows: []*Window{}}
		specs := list(p, "initial_windows")
		if specs == nil && p["layout"] != nil {
			specs = []any{p}
		}
		if err := capacity("windows", d.opts.maxWindows, 0, len(specs)); err != nil {
			return nil, err
		}
		pending := len(d.blocks)
		for i, item := range specs {
			opts, _ := item.(M)
			if _, e := normalizedLabel(opts, "window_label"); e != nil {
				return nil, e
			}
			size, e := d.layoutSize(obj(opts, "layout"), 0)
			if e != nil {
				if failure, ok := e.(*requestError); ok {
					return nil, &requestError{failure.code, fmt.Sprintf("initial_windows[%d]: %s", i, failure.message), failure.status}
				}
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
			w, e := d.newWindow(s, opts, "", peer)
			if e != nil {
				for _, old := range s.Windows {
					d.discard(old.keys())
				}
				return nil, e
			}
			s.Revision++
			windows = append(windows, M{"window_id": w.ID, "block_ids": w.keys(), "revision": s.Revision})
		}
		d.Sessions = append(d.Sessions, s)
		d.Active = s.ID
		d.tidy()
		d.sessionCreated(s)
		result := M{"session_id": s.ID}
		if len(windows) > 0 {
			result["initial_windows"] = windows
			result["window_id"] = s.Active
			result["block_id"] = s.window(s.Active).Focus
		}
		return result, nil
	}
	sid, wid, key := str(p, "session_id"), str(p, "window_id"), str(p, "block_id")
	// Public data requests must name the session and block explicitly.
	// Don't resolve a missing ID to whichever pane happens to have focus.
	if method == "data.connect" && peer.revision > 0 && !peer.gui {
		if s := d.session(sid); sid == "" || s == nil || s.ID != sid {
			return nil, &requestError{"session_not_found", "session " + first(sid, "session:00000000-0000-0000-0000-000000000000") + " not found", 404}
		}
		if !peer.attached[sid] {
			return nil, &requestError{"conflict", "stream is not attached to session " + sid, 409}
		}
		if b := d.blocks[key]; b == nil || b.Session != sid || b.held {
			return nil, &requestError{"not_found", "block not found: " + first(key, "block:00000000-0000-0000-0000-000000000000"), 404}
		}
	}
	if method == "block.close" && peer.revision > 0 && !peer.gui && (key == "") == (wid == "") {
		return nil, badRequest("send a block_id or a window_id")
	}
	if strings.HasPrefix(sid, "session:") && strings.HasPrefix(key, "block:") && blockOperation(method) {
		if b := d.blocks[key]; b == nil || b.Session != sid || b.held {
			return nil, &requestError{"not_found", "block not found: " + key, 404}
		}
	}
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
	s := d.session(first(sid, key, wid, str(p, "anchor_id"), str(p, "layer_id"), d.Active))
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
	previousActive := s.Active
	done := func(name string) (any, error) {
		d.tidy()
		if name == "block_created" || name == "window_created" {
			ids, placed := ok["block_ids"].([]string)
			if !placed {
				ids = []string{str(ok, "block_id")}
			}
			d.createdBlocks(s, peer, ids, !placed)
			if !placed {
				ok["revision"] = s.Revision
				return ok, nil
			}
		}
		if name != "session_view_changed" && name != "block_created" && name != "active_window_changed" {
			d.publish(name, ev, true)
		}
		d.layoutChanged(s, previousActive)
		ok["revision"] = s.Revision
		return ok, nil
	}
	undo, undoErr := undoRequest(peer, sid, p)
	if undoErr != nil {
		return nil, undoErr
	}
	keep := (!peer.gui && peer.revision > 0) || flag(p, "keep_session", false)
	// Only the native desktop uses this extra response field. Capture the shell
	// directory before removal even when its prompt did not emit OSC 7.
	if peer.gui && undo != nil && (method == "block.close" || method == "session.close_window") {
		if current := d.blocks[key]; current != nil && current.Creator == terminal {
			ok["cwd"] = current.Cwd
			if current.PID > 0 && !current.Exited {
				if _, detail := current.describeProcess(current.PID); str(detail, "cwd") != "" {
					ok["cwd"] = detail["cwd"]
				}
			}
		}
	}
	switch method {
	case "session.attach":
		d.attachClient(peer, sid)
		return M{"client_id": peer.ID, "view": d.view(s)}, nil
	case "session.detach":
		d.clearUndo(func(u undoItem) bool { return u.owner == peer.ID && u.session == s })
		d.detachClient(peer, s)
		return ok, nil
	case "session.help":
		return d.help(), nil
	case "session.view":
		return d.view(s), nil
	case "session.new_block":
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
		return done("block_created")
	case "session.own_block", "session.disown_block":
		return d.claim(peer, s, p, method == "session.own_block")
	case "session.list_blocks":
		blocks := s.allBlocks()
		slices.SortFunc(blocks, func(a, b *Block) int { return strings.Compare(a.ID, b.ID) })
		return M{"blocks": publicBlocks(blocks, true)}, nil
	case "session.new_window":
		win, e := d.newWindow(s, p, cwd, peer)
		if e != nil {
			return nil, e
		}
		if flag(p, "focus", true) {
			d.noteFocus(peer, win.Focus)
			d.Active = sid
		}
		ok = M{"window_id": win.ID, "block_ids": win.keys(), "block_id": win.Focus}
		ev = M{"session_id": sid, "window_id": win.ID, "label": win.Label}
		return done("window_created")
	case "session.move":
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
	case "session.set_label":
		label, err := normalizedLabel(p, "label")
		if err != nil {
			return nil, err
		}
		if s.Label == first(label, defaultSessionName(s.ID)) {
			return M{"revision": s.Revision}, nil
		}
		s.Label = first(label, defaultSessionName(s.ID))
		ev["label"] = s.Label
		return done("session_label_changed")
	case "session.destroy":
		d.destroySession(s, undo)
		return ok, nil
	}
	b := d.blocks[key]
	if b == nil {
		return nil, fmt.Errorf("session has no target block")
	}
	if b.plugin != nil && (method == "session.describe_block" || method == "block.method" || method == "block.event" || method == "client.key" || method == "data.connect" || strings.HasPrefix(method, b.Creator+".") || strings.HasPrefix(method, terminal+".")) {
		return d.pluginRequest(b, method, p)
	}
	if b.service() {
		switch {
		case method == "session.describe_block":
			return M{"block": publicBlock(b, true), "api": b.serviceAPI()}, nil
		case method == "block.method":
			return d.serviceMethod(peer, b, str(p, "method"), obj(p, "args"))
		case strings.HasPrefix(method, b.Creator+"."):
			return d.serviceMethod(peer, b, strings.TrimPrefix(method, b.Creator+"."), obj(p, "args"))
		case method == "client.key", method == "block.event", strings.HasPrefix(method, terminal+"."):
			return nil, badRequest("not a terminal")
		}
	}
	if b.Creator == onboarding {
		if method == "session.describe_block" {
			return M{"block": publicBlock(b, true), "api": onboardingAPI}, nil
		}
		if method == "block.method" || strings.HasPrefix(method, onboarding+".") {
			name := str(p, "method")
			if method != "block.method" {
				name = strings.TrimPrefix(method, onboarding+".")
			}
			return d.onboardingMethod(b, name, p)
		}
		if method == "client.key" || method == "block.event" || strings.HasPrefix(method, terminal+".") {
			return nil, fmt.Errorf("not a terminal")
		}
	}
	if method == "data.connect" {
		return d.ticketFor(peer, b, p)
	}
	if method == "client.key" {
		data, err := b.ghost.encodeClientKey(obj(p, "key"))
		if err != nil {
			return nil, err
		}
		if len(data) == 0 {
			return M{"handled": false}, nil
		}
		return M{"handled": false}, peer.followInput(b, len(data), b.writeKey(data))
	}
	if strings.HasPrefix(method, terminal+".") || method == "block.method" || method == "block.event" {
		name := strings.TrimPrefix(method, terminal+".")
		if method == "block.method" {
			name = str(p, "method")
		}
		args := obj(p, "args")
		if method == "block.event" {
			args = obj(p, "event")
		} else if _, ok := p["args"].(M); !ok && p["args"] != nil {
			return nil, badRequest("expected terminal method arguments to be an object")
		}
		return d.terminalMethod(peer, b, name, args)
	}
	switch method {
	case "session.describe_block":
		return M{"block": publicBlock(b, true), "api": blockAPI}, nil
	case "session.set_block_label":
		label, err := normalizedLabel(p, "label")
		if err != nil {
			return nil, err
		}
		if b.Label == first(label, defaultLabel("Block", b.ID)) {
			return M{"revision": s.Revision}, nil
		}
		b.Label = first(label, defaultLabel("Block", b.ID))
		ev["label"] = b.Label
		if detached != nil {
			d.event("block_label_changed", ev)
			return M{"revision": s.Revision}, nil
		}
		return done("block_label_changed")
	}
	if method == "session.new_split" || method == "session.move_block" {
		if err := validateSplitRatio(p); err != nil {
			return nil, err
		}
	}
	if detached != nil {
		switch method {
		case "block.close":
			ok["block_id"] = key
			ev["creator_name"], ev["flavor"], ev["label"], ev["reason"] = b.Creator, b.Flavor, b.Label, "request"
			s.Detached = remove(s.Detached, b)
			d.discard([]string{key})
			d.event("block_closed", ev)
			ok["revision"] = s.Revision
			return ok, nil
		case "session.move_block":
			anchor := str(p, "anchor_block_id")
			w = s.window(anchor)
			if w == nil || d.blocks[anchor] == nil {
				return nil, fmt.Errorf("invalid anchor")
			}
			if err := capacity("panes", d.opts.maxPanes, len(w.keys()), 1); err != nil {
				return nil, err
			}
			target := w.layer(anchor).Root.find(anchor)
			target.split(p, &Node{Block: key})
			ok["created_split_id"] = target.ID
			s.Detached = remove(s.Detached, b)
			return done("session_view_changed")
		}
		if method == "session.focus_block" {
			return nil, &requestError{"not_found", fmt.Sprintf("block %s not found in any window", key), 404}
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
		return done("session_view_changed")
	case "session.detach_block":
		s.detach(w, b)
		return done("session_view_changed")
	case "session.set_window_label":
		label, err := normalizedLabel(p, "label")
		if err != nil {
			return nil, err
		}
		if w.Label == first(label, defaultLabel("Window", w.ID)) {
			return M{"revision": s.Revision}, nil
		}
		w.Label = first(label, defaultLabel("Window", w.ID))
		ev["label"] = w.Label
		return done("window_label_changed")

	case "session.close_window":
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
	case "block.close":
		if len(w.keys()) == 1 && flag(p, "keep_last", false) {
			return nil, badRequest("the window must keep a block")
		}
		ok["block_id"] = key
		closed := d.closingBlocks(s, []string{key}, undo)
		d.closeBlock(s, w, key, undo, keep)
		d.afterClose(s, w, previousActive, closed)
		ok["revision"] = s.Revision
		return ok, nil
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
		return done("active_window_changed")
	case "session.focus_next_pane", "session.focus_previous_pane", "session.focus_direction":
		next := w.paneTarget(method, key, str(p, "direction"), flag(p, "wrap", false))
		if next == "" || next == w.Focus {
			return M{"revision": s.Revision}, nil
		}
		d.focus(peer, s, w, next)
		ev["block_id"] = next
		return done("session_view_changed")
	case "session.move_window", "session.transfer_window":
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
		return done("block_created")
	case "session.zoom_block":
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
		return done("session_view_changed")
	case "session.resize_pane":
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
		return done("session_view_changed")
	case "session.swap_blocks", "session.move_block":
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
		return done("session_view_changed")
	case "session.float_block":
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
		return done("session_view_changed")
	case "session.resize_layer", "session.set_layer_state", "session.raise_layer", "session.lower_layer", "session.close_layer":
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
			return done("session_view_changed")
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
		return done("session_view_changed")
	default:
		return nil, missingMethod(method)
	}
}
func (d *Server) terminalMethod(peer *Peer, b *Block, name string, a M) (any, error) {
	switch name {
	case "clipboard_read":
		return b.clipboardRead(a)
	case "ports":
		return d.listeningPorts(b), nil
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
		out := M{}
		if b.reportedPWD != "" {
			out["pwd"] = b.reportedPWD
		}
		if b.pwdProgram != nil {
			out["owner"] = b.pwdProgram
		}
		return out, nil
	case "title":
		out := M{"title": b.Title}
		if b.TitleProgram != nil {
			out["owner"] = b.TitleProgram
		}
		return out, nil
	case "size":
		requests := make([]M, 0, len(b.desired))
		for id, sz := range b.desired {
			requests = append(requests, M{"client_id": id, "columns": sz.cols, "rows": sz.rows, "updated_at": sz.updated})
		}
		slices.SortFunc(requests, func(a, b M) int { return b["updated_at"].(time.Time).Compare(a["updated_at"].(time.Time)) })
		var owner any
		if b.Owner != "" {
			owner = b.Owner
		}
		return M{"columns": b.Cols, "rows": b.Rows, "owner": owner, "cell_width_px": b.cellWidth, "cell_height_px": b.cellHeight, "desired": requests}, nil
	case "modes":
		return b.modes(), nil
	case "input_mode":
		return b.inputMode()
	case "blob_read":
		return b.readBlob(a)
	case "process":
		return b.process(), nil
	case "program_resume_records":
		d.checkProgram(b, false)
		return b.resumeRecords(), nil
	case "program_status":
		records := []M{}
		for id := range b.records {
			records = append(records, b.statusRecord(id))
		}
		return M{"records": records}, nil
	case "format":
		return b.captureRequest(a)
	case "list_dir":
		return b.listDir(a)
	case "resize":
		cols, rows := int(num(a, "cols", num(a, "columns", 80))), int(num(a, "rows", 24))
		if cols < 1 || rows < 1 || cols > 1024 || rows > 512 {
			return nil, fmt.Errorf("invalid terminal size")
		}
		size := terminalSizeRequest{cols, rows, int(num(a, "cell_width_px", 0)), int(num(a, "cell_height_px", 0)), time.Now()}
		return M{}, d.requestGrid(peer, b, size)
	case "clear", "reset":
		seq := "\x18\x1bc" // Cancel an unfinished escape sequence before RIS.
		if name == "reset" {
			b.reportStatus("state=clear", d.terminalEvents(b))
		} else {
			seq = b.clearSequence()
			if seq == "" {
				return M{}, nil
			}
		}
		b.writeVT([]byte(seq))
		// The portable VT treats ED 3 as an erase of the visible screen too.
		// Clear its history explicitly so both renderers retain the edit line.
		b.vt.WriteString(strings.TrimSuffix(seq, "\x1b[3J"))
		b.vt.ClearScrollback()
		d.output(b, []byte(seq))
		return M{}, nil
	case "input":
		data, err := b.encodeParts(a)
		if err != nil {
			return nil, badRequest("invalid input: " + err.Error())
		}
		return M{"bytes_written": len(data)}, peer.followInput(b, len(data), b.write(data))
	case "block.event":
		return M{}, d.terminalEvent(peer, b, a)
	case "write":
		text := first(str(a, "data"), str(a, "text"))
		if raw := str(a, "base64"); raw != "" {
			v, e := base64.StdEncoding.DecodeString(raw)
			if e != nil {
				return nil, e
			}
			text = string(v)
		}
		return M{"bytes_written": len(text)}, peer.followInput(b, len(text), b.write([]byte(text)))
	}
	return nil, fmt.Errorf("unknown terminal method %q", name)
}
