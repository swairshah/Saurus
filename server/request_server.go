package main

import (
	"fmt"
	"maps"
	"os"
	"slices"
	"time"
)

// saurusCloseEmptySession handles saurus.close_empty_session.
func (c *call) saurusCloseEmptySession() (any, error) {
	d, peer, p, ok := c.d, c.peer, c.p, c.ok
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
}

// saurusPlugins handles saurus.plugins.
func (c *call) saurusPlugins() (any, error) {
	d := c.d
	return M{"plugins": d.pluginStatus()}, nil
}

// saurusOrigins handles saurus.origins.
func (c *call) saurusOrigins() (any, error) {
	d, peer, p := c.d, c.peer, c.p
	return d.changeOrigin(peer, p)
}

// serverPairingOpen handles server.pairing.open and 4 related methods.
func (c *call) serverPairingOpen() (any, error) {
	d, peer, method, p := c.d, c.peer, c.method, c.p
	return d.pairCommand(peer, method, p)
}

// helpAll handles help.all.
func (c *call) helpAll() (any, error) {
	d := c.d
	return d.help(), nil
}

// saurusControl handles saurus.control.
func (c *call) saurusControl() (any, error) {
	peer, p, ok := c.peer, c.p, c.ok
	peer.disableControl = !flag(p, "enabled", true)
	return ok, nil
}

// saurusSubscribe handles saurus.subscribe.
func (c *call) saurusSubscribe() (any, error) {
	d, peer, p := c.d, c.peer, c.p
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
}

// saurusWatch handles saurus.watch.
func (c *call) saurusWatch() (any, error) {
	d, peer, p, ok := c.d, c.peer, c.p, c.ok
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
}

// saurusSelection handles saurus.selection.
func (c *call) saurusSelection() (any, error) {
	d, peer, p, ok := c.d, c.peer, c.p, c.ok
	d.desktopSelection(peer, p)
	return ok, nil
}

// saurusState handles saurus.state.
func (c *call) saurusState() (any, error) {
	d, peer := c.d, c.peer
	return d.desktopState(d.desktopSession(peer)), nil
}

// serverApplePrivacyStatus handles server.apple.privacy_status.
func (c *call) serverApplePrivacyStatus() (any, error) {
	exe, _ := os.Executable()
	return M{"responsible_path": exe, "services": services()}, nil
}

// serverAppleGrantFileAccess handles server.apple.grant_file_access.
func (c *call) serverAppleGrantFileAccess() (any, error) {
	peer, p := c.peer, c.p
	return readableFiles(peer, p)
}

// serverVersion handles server.version.
func (c *call) serverVersion() (any, error) {
	return versionInfo(), nil
}

// serverWhoami handles server.whoami.
func (c *call) serverWhoami() (any, error) {
	peer := c.peer
	return M{"principal": peer.identity(), "account": accountName()}, nil
}

// serverStatus handles server.status, saurus.status.
func (c *call) serverStatus() (any, error) {
	d, peer, method := c.d, c.peer, c.method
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
	status := M{"api_revision": apiRevision, "api_min_revision": 0, "started_at": d.started, "instance_id": d.instance, "listeners": listeners, "tailscale": ts, "host_id": d.HostID, "session_count": len(d.Sessions), "exit_empty": d.opts.exitEmpty, "pid": os.Getpid(), "config": fields(d.config.configVersion, "generation hash")}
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
}

// serverStop handles server.stop.
func (c *call) serverStop() (any, error) {
	d, p, ok := c.d, c.p, c.ok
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
}

// sessionBootstrap handles session.bootstrap.
func (c *call) sessionBootstrap() (any, error) {
	d, peer, p := c.d, c.peer, c.p
	return d.bootstrap(peer, p)
}

// sessionList handles session.list, session.attach_all.
func (c *call) sessionList() (any, error) {
	d, peer, method, p := c.d, c.peer, c.method, c.p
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
}

// targetComplete handles target.complete, target.resolve.
func (c *call) targetComplete() (any, error) {
	d, method, p := c.d, c.method, c.p
	return d.targetRequest(method, p)
}

// hostsList handles hosts.list, hosts.put, hosts.remove.
func (c *call) hostsList() (any, error) {
	d, method, p := c.d, c.method, c.p
	return d.hostRequest(method, p)
}

// clientKeymap handles client.keymap.
func (c *call) clientKeymap() (any, error) {
	d, peer, p := c.d, c.peer, c.p
	return d.keymap(peer, p)
}

// saurusKeymap handles saurus.keymap.
func (c *call) saurusKeymap() (any, error) {
	d := c.d
	result := maps.Clone(d.config.meta)
	result["config"] = d.config.configVersion
	return result, nil
}

// clientActions handles client.actions.
func (c *call) clientActions() (any, error) {
	d := c.d
	return d.config.meta, nil
}

// clientList handles client.list, session.list_clients.
func (c *call) clientList() (any, error) {
	d, peer, method, p := c.d, c.peer, c.method, c.p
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
}

// clientInspect handles client.inspect.
func (c *call) clientInspect() (any, error) {
	d, method, p := c.d, c.method, c.p
	if p["client_id"] == nil {
		return nil, badRequest("decoding client.inspect input: client_id is required")
	}
	key, err := canonicalTargetID(method, "client", str(p, "client_id"))
	if err != nil {
		return nil, err
	}
	return d.inspectClient(key)
}

// clientSetLabel handles client.set_label.
func (c *call) clientSetLabel() (any, error) {
	d, peer, p := c.d, c.peer, c.p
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
}

// clientReply handles client.reply.
func (c *call) clientReply() (any, error) {
	d, peer, p := c.d, c.peer, c.p
	return d.reply(peer, p)
}

// clientUndoClose handles client.undo_close.
func (c *call) clientUndoClose() (any, error) {
	d, peer, p, ok := c.d, c.peer, c.p, c.ok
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
}

// focusHistoryReverse handles focus_history.reverse.
func (c *call) focusHistoryReverse() (any, error) {
	d, peer, p := c.d, c.peer, c.p
	return d.previousFocus(peer, p)
}

// blockCreatorList handles block_creator.list.
func (c *call) blockCreatorList() (any, error) {
	d := c.d
	return M{"creators": d.creators()}, nil
}

// sessionCreate handles session.create.
func (c *call) sessionCreate() (any, error) {
	d, peer, p := c.d, c.peer, c.p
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
			if failure, ok := asRequestError(e); ok {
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
