package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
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
	result := M{"rex_version": version, "platform": runtime.GOOS + "_" + runtime.GOARCH, "api_revision": apiRevision, "api_min_revision": 0, "dirty": false}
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
	if peer != nil && peer.publicAPI() &&
		(peer.attached != nil || peer.scope != "" || blockOperation(method)) {
		if err := validateControlTarget(method, p); err != nil {
			return nil, err
		}
	}
	// Check the stream before consulting idempotency receipts. The native CLI
	// also has shorthand commands with no session or with an unresolved label.
	if sid := str(p, "session_id"); peer != nil && peer.publicAPI() && strings.HasPrefix(sid, "session:") {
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
	if p != nil && p.publicAPI() {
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
	if peer != nil && peer.publicAPI() {
		if err := validateLayoutInput(method, p); err != nil {
			return nil, err
		}
	}
	ok := M{}
	c := &call{d: d, peer: peer, method: method, p: p, ok: ok}
	if h := serverMethods[method]; h != nil {
		return h(c)
	}
	sid, wid, key := str(p, "session_id"), str(p, "window_id"), str(p, "block_id")
	// Public data requests must name the session and block explicitly.
	// Don't resolve a missing ID to whichever pane happens to have focus.
	if method == "data.connect" && peer.publicAPI() {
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
	if method == "block.close" && peer.publicAPI() && (key == "") == (wid == "") {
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
	undo, undoErr := undoRequest(peer, sid, p)
	if undoErr != nil {
		return nil, undoErr
	}
	keep := peer.publicAPI() || flag(p, "keep_session", false)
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
	c.sid, c.wid, c.key, c.s, c.w, c.detached, c.cwd = sid, wid, key, s, w, detached, cwd
	c.ev, c.previousActive, c.undo, c.keep = ev, previousActive, undo, keep
	if h := sessionMethods[method]; h != nil {
		return h(c)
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
	c.b = b
	if h := blockMethods[method]; h != nil {
		return h(c)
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
			return c.done("session_view_changed")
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
	c.w, c.l = w, l
	if h := windowMethods[method]; h != nil {
		return h(c)
	}
	return nil, missingMethod(method)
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
