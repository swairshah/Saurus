package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/gorilla/websocket"
	"golang.org/x/term"
	"io"
	"maps"
	"os"
	"os/signal"
	"slices"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// Native clients consume one state tree and a set of ordered PTY byte
// streams. Keep the original session views around for request addressing.
type publicDesktop struct {
	*publicClient
	config         M
	hosts          []M
	keymapParams   M
	orderedWrites  bool
	orderedParts   bool
	orderedResizes bool
	clientID       string
	prepared       string
	preparedAt     time.Time
	probedGrid     *gridCandidate
	upgrade        *terminalDial
	selected       *selectedDisplay
	launchTicket   *controlQuery
	splitOpens     map[string]*terminalOpen
	legacyBoot     bool
	sessions       []string
	emptied        map[string]float64
	details        map[string]M
	launches       map[string]terminalLaunch
	sizes          map[string]terminalSizeRequest
	streams        map[string]*terminalStream
	watched        map[string]bool
	restored       map[string]string
	background     backgroundPanes
	notifyPaused   bool
	noticeSession  string
	previews       map[string]*prefetchedPane
	previewBytes   atomic.Int64
	previewSession string
	startupTabs    startupTickets
	startup        *startupMetadata
	completedPane  string
	completedAt    time.Time
	openSlots      chan struct{}
	encoder        *json.Encoder
	packets        chan streamPacket
	stopped        chan struct{}
}
type streamPacket struct {
	source  *terminalStream
	preview *prefetchedPane
	unseen  *prefetchedPane
	id      string
	replay  bool
	data    []byte
	err     error
}

type terminalLaunch struct {
	session, cwd string
	siblings     []string
}

type paneInspection struct {
	program                              string
	process, title, status, step, plugin *controlQuery
	work                                 workReport
}

// A whole agent turn can fit between two program_status reads. Retain
// just the latest work report for each pane, never its message or title.
type workReport struct {
	id, at             string
	completed, cleared bool
}

// Called by the control reader under publicClient.mu.
func (r *publicClient) trackWork(bid string, payload M) {
	w, tracked := r.work[bid]
	if ids := list(payload, "ids"); ids != nil {
		for _, id := range ids {
			if tracked && id == w.id {
				// A prompt can clear a completed status in the same PTY
				// write. Keep its marker, without resurrecting the status.
				if w.completed {
					w.cleared = true
					r.work[bid] = w
				} else {
					delete(r.work, bid)
				}
				break
			}
		}
		return
	}
	record := obj(payload, "record")
	id := str(record, "id")
	if w.cleared {
		delete(r.work, bid)
	}
	switch str(record, "state") {
	case "working", "running":
		r.work[bid] = workReport{id: id, at: str(record, "updated_at")}
	case "done", "idle":
		if !w.cleared && w.finished(record) {
			w.completed = true
			r.work[bid] = w
		}
	case "blocked", "error":
		if w.id == id {
			delete(r.work, bid)
		}
	}
}

func (w workReport) finished(record M) bool {
	state := str(record, "state")
	if w.at == "" || str(record, "id") != w.id || (state != "done" && state != "idle") {
		return false
	}
	// A work event can overtake a preceding inspection's reply. Both times
	// come from the same server, including its offset and fractional seconds.
	start, e1 := time.Parse(time.RFC3339Nano, w.at)
	end, e2 := time.Parse(time.RFC3339Nano, str(record, "updated_at"))
	return e1 == nil && e2 == nil && !end.Before(start)
}

type foregroundChange struct {
	identity  foregroundIdentity
	cwd       string
	ancestors []int
}

func readForegroundChange(payload M) foregroundChange {
	update := foregroundChange{identity: programIdentity(payload), cwd: str(obj(payload, "foreground"), "cwd")}
	for _, a := range asMaps(payload, "ancestors") {
		update.ancestors = append(update.ancestors, int(num(a, "pid", 0)))
	}
	return update
}

// A restarted shell needs fresh child and exit information. The usual
// foreground transitions describe the existing shell or its descendants.
func (u foregroundChange) apply(details M) bool {
	child := int(num(details, "pid", 0))
	if child <= 1 || u.identity.PID <= 1 || u.identity.Name == "" || u.cwd == "" ||
		(u.identity.PID != child && !slices.Contains(u.ancestors, child)) {
		return false
	}
	details["foreground"], details["program"], details["cwd"] = u.identity, u.identity.Name, u.cwd
	return true
}

func (batch *controlBatch) inspect(sid string, b M) paneInspection {
	bid := str(b, "block_id")
	method := func(name string) *controlQuery {
		return batch.add("block.method", M{"session_id": sid, "block_id": bid, "method": name, "args": M{}})
	}
	info := paneInspection{program: str(b, "label")}
	switch str(b, "creator_name") {
	case onboarding:
		info.step = method("state")
	case terminal:
		info.process, info.title, info.status = method("process"), method("title"), method("program_status")
	default:
		info.plugin = batch.add("session.describe_block", M{"session_id": sid, "block_id": bid})
	}
	return info
}

func (info paneInspection) details() M {
	result := M{"program": info.program}
	if info.step != nil {
		result["step"] = info.step.result["step"]
		return result
	}
	if info.plugin != nil {
		if info.plugin.err == nil {
			result["plugin_methods"] = sortedMethods(obj(info.plugin.result, "api"))
		}
		return result
	}
	if process := info.process.result; info.process.err == nil {
		child, fg := obj(process, "child"), obj(process, "foreground")
		result["program"] = first(str(fg, "name"), str(child, "name"), "shell")
		result["foreground"] = programIdentity(process)
		result["pid"] = child["pid"]
		result["cwd"] = first(str(fg, "cwd"), str(child, "cwd"))
		if exit := obj(process, "last_exit"); len(exit) > 0 && len(child) == 0 {
			result["exited"] = true
			result["exit_code"] = exit["exit_code"]
		}
	}
	result["title"] = info.title.result["title"]
	result["title_owner"] = info.title.result["owner"]
	records := asMaps(info.status.result, "records")
	if len(records) == 0 && info.status.err == nil && info.work.cleared {
		result["work_started"] = info.work.at
	}
	if len(records) > 0 {
		result["status_count"] = len(records)
		var rank int
		var primary M
		for _, rec := range records {
			state := str(rec, "state")
			order := map[string]int{"idle": 1, "done": 2, "working": 3, "running": 3, "blocked": 4, "error": 5}[state]
			if order > rank || (order == rank && !newerStatus(str(primary, "updated_at"), str(rec, "updated_at"))) {
				primary = rec
				result["state"] = state
				result["message"] = rec["msg"]
				result["status_title"] = rec["title"]
				result["app"] = first(str(rec, "effective_app"), str(rec, "app"))
				result["progress"] = rec["progress"]
				rank = order
			}
		}
		if updated := str(primary, "updated_at"); updated != "" {
			result["status_updated_at"] = updated
		}
		if pid := num(obj(primary, "owner"), "pid", 0); pid > 0 {
			result["status_pid"] = pid
		}
		if info.work.finished(primary) {
			result["work_started"] = info.work.at
		}
		if rows := desktopStatusRows(records); rows != nil {
			result["status_rows"] = rows
		}
	}
	return result
}
func flattened(n M) M {
	if s := obj(n, "split"); len(s) > 0 {
		v := fields(s, "direction ratio split_id")
		v["rect"] = n["rect"]
		v["before"] = flattened(obj(s, "before"))
		v["after"] = flattened(obj(s, "after"))
		return v
	}
	return n
}

func bootstrapViews(reply M) map[string]M {
	views := map[string]M{}
	for _, entry := range append(asMaps(reply, "attached_sessions"), obj(reply, "selected_session")) {
		view := obj(entry, "view")
		sid := str(view, "session_id")
		if sid != "" && sid == str(obj(entry, "session"), "session_id") {
			views[sid] = view
		}
	}
	return views
}

// The first connection has no saved sidebar IDs. With a large directory,
// one session.attach per view would take several serial control batches.
// Request the remaining views together, without tickets or a new selection.
// Keep the first directory authoritative. Snapshot reconciles in-flight
// revisions and retries individual missing or rejected attachments.
func (d *publicDesktop) fetchStartupViews(initial M) error {
	client := str(initial, "client_id")
	sessions := asMaps(obj(initial, "attach_all"), "sessions")
	if client == "" || len(sessions) <= maxControlBatch {
		return nil
	}
	known := bootstrapViews(initial)
	var missing []string
	for _, session := range sessions {
		if sid := str(session, "session_id"); sid != "" && known[sid] == nil {
			missing = append(missing, sid)
		}
	}
	if len(missing) <= maxControlBatch {
		return nil
	}
	var views controlBatch
	for group := range slices.Chunk(missing, maxControlBatch) {
		views.add("session.bootstrap", M{"event_scope": "session", "attach_session_ids": group})
	}
	if err := d.exchange(views, 12*time.Second); err != nil {
		return err
	}
	for _, q := range views {
		if q.err != nil || str(q.result, "client_id") != client {
			continue
		}
		requested := q.params["attach_session_ids"].([]string)
		for _, entry := range asMaps(q.result, "attached_sessions") {
			sid := str(obj(entry, "session"), "session_id")
			if slices.Contains(requested, sid) && str(obj(entry, "view"), "session_id") == sid {
				initial["attached_sessions"] = append(list(initial, "attached_sessions"), entry)
			}
		}
	}
	return nil
}

func terminalTicketRequest() []M {
	return []M{{"creator_name": terminal, "data_ref_id": "terminal", "subprotocol": dataProtocol}}
}

func terminalTicketRow(row M, sid, bid string) *controlQuery {
	if bid == "" || str(row, "session_id") != sid || str(row, "block_id") != bid ||
		str(row, "data_ref_id") != "terminal" || str(row, "subprotocol") != dataProtocol || str(row, "ticket") == "" {
		return nil
	}
	return &controlQuery{method: "data.connect", params: M{"session_id": sid, "block_id": bid}, result: row}
}

func bootstrapTicket(reply M, sid, bid string) *controlQuery {
	for _, row := range asMaps(reply, "data_tickets") {
		if q := terminalTicketRow(row, sid, bid); q != nil {
			return q
		}
	}
	return nil
}

func (d *publicDesktop) readHosts(q *controlQuery) {
	// An older server can reject this optional method. Keep the last
	// directory on a failed refresh. An empty array really removes all hosts.
	if q == nil || q.err != nil || list(q.result, "hosts") == nil {
		return
	}
	rows := []M{}
	for _, row := range asMaps(q.result, "hosts") {
		if record, err := validatedHost(row); err == nil && validHostID(str(record, "id")) {
			rows = append(rows, desktopHost(record))
		}
	}
	d.hosts = rows
}

func (d *publicDesktop) snapshot(force bool, initial M) (M, error) {
	return d.readSnapshot(force, initial, false)
}

func (d *publicDesktop) readSnapshot(force bool, initial M, layoutFirst bool) (M, error) {
	d.mu.Lock()
	update, dirty, changed := d.refreshList, d.revisions, d.metadata
	refreshKeys := d.refreshKeys
	d.refreshKeys = false
	refreshHosts := d.refreshHosts
	d.refreshHosts = false
	reloadViews := force || d.reloadViews
	newSessions := d.createdIDs
	d.createdIDs = nil
	closed := d.closedIDs
	d.closedIDs = make(map[string]bool)
	foregrounds := d.foregrounds
	d.foregrounds = make(map[string]foregroundChange)
	d.revisions = map[string]bool{}
	d.metadata = map[string]bool{}
	d.refreshList, d.reloadViews = false, false
	d.mu.Unlock()
	// The server detaches every client on destruction. Even if the same
	// session is already back in the list, it needs a new attachment.
	for id := range closed {
		delete(d.attached, id)
		delete(d.views, id)
		delete(d.emptied, id)
	}
	for bid, change := range foregrounds {
		if !force && !changed[bid] && !change.apply(d.details[bid]) {
			changed[bid] = true
		}
	}
	// A bootstrap reply can include the selected view on first connect
	// or several views on reconnect. In-flight events still win over it.
	boot := bootstrapViews(initial)
	if initial["attach_all"] != nil {
		d.clientID = str(initial, "client_id")
		initial = obj(initial, "attach_all")
	}
	// A creation or Undo reply identifies the shell. Ask for its metadata
	// alongside the view, even when the server has not sent a revision yet.
	var views, metadata controlBatch
	var keys *controlQuery
	if refreshKeys && d.keymapParams != nil {
		keys = views.add("client.keymap", d.keymapParams)
	}
	var hosts *controlQuery
	if refreshHosts {
		hosts = views.add("hosts.list", M{})
	}
	queries := map[string]*controlQuery{}
	early := map[string]paneInspection{}
	requestView := func(sid string) {
		if queries[sid] != nil {
			return
		}
		method := "session.view"
		if !d.attached[sid] {
			method = "session.attach"
		}
		queries[sid] = views.add(method, M{"session_id": sid})
	}
	var bootstrap *controlQuery
	for bid, launch := range d.launches {
		sid := launch.session
		if sid == "" {
			continue
		}
		fresh := !d.attached[sid]
		if fresh {
			update = true
		}
		// Rex can service requests in a batch out of order. Bootstrap
		// attaches a new session before issuing tickets on that connection.
		if fresh && d.preparing(bid) && !d.legacyBoot {
			bootstrap = views.add("session.bootstrap", M{
				"event_scope": "session", "attach_session_ids": []string{sid},
				"data_tickets": terminalTicketRequest(),
			})
		} else {
			requestView(sid)
			if !fresh && d.preparing(bid) {
				d.launchTicket = views.terminalTicket(sid, bid)
			}
		}
		early[bid] = views.inspect(sid, M{"block_id": bid, "creator_name": terminal})
		// A restored tab can contain several splits. Leave room for
		// the directory request and validate each reply against the view.
		for _, other := range launch.siblings {
			if len(views)+4 >= maxControlBatch {
				break
			}
			if early[other].process == nil {
				early[other] = views.inspect(sid, M{"block_id": other, "creator_name": terminal})
				if o := d.splitOpens[other]; o != nil && !fresh && d.preparing(bid) {
					o.ticket = views.terminalTicket(sid, other)
				}
			}
		}
	}
	// A shell from the previous launch often finishes starting up just
	// as the user opens the next tab. Inspect known, changed terminals in
	// the same round trip. Check their placement against the new view below.
	if len(d.launches) > 0 {
		for bid, needsInfo := range changed {
			if len(views)+3 >= maxControlBatch {
				break
			}
			if !needsInfo || early[bid].process != nil || d.details[bid]["foreground"] == nil {
				continue
			}
			for sid, view := range d.views {
				if d.attached[sid] && windowFor(view, bid) != nil {
					early[bid] = views.inspect(sid, M{"block_id": bid, "creator_name": terminal})
					break
				}
			}
		}
	}
	if force || update {
		m := initial
		if m["sessions"] == nil || update {
			directory := bootstrap
			if directory == nil {
				directory = views.add("session.list", M{})
			}
			// Another client can create a session and select it immediately.
			// Its event already identifies the session. Fetch the attachment
			// with the directory, which still decides membership and order.
			for sid := range newSessions {
				if len(views) >= maxControlBatch {
					break
				}
				if !d.attached[sid] && (bootstrap == nil || d.launches[d.prepared].session != sid) {
					requestView(sid)
				}
			}
			// A directory event changes membership or order. Attached
			// sessions report their own layout revisions independently.
			// Fetch just those views alongside the list and ignore replies
			// for sessions that disappeared in the meantime.
			for _, sid := range d.sessions {
				if d.attached[sid] && (reloadViews || dirty[sid]) {
					requestView(sid)
				}
			}
			if err := d.exchange(views, 12*time.Second); err != nil {
				return nil, err
			}
			m = directory.result
			if bootstrap != nil {
				sid := d.launches[d.prepared].session
				m = obj(bootstrap.result, "attach_all")
				if bootstrap.err != nil || m["sessions"] == nil {
					// Fall back to the regular directory and attachment flow.
					var err error
					m, err = d.call("session.list", M{})
					if err != nil {
						return nil, err
					}
				} else if view := bootstrapViews(bootstrap.result)[sid]; view != nil {
					queries[sid] = &controlQuery{method: "session.attach",
						result: M{"client_id": bootstrap.result["client_id"], "view": view}}
					d.launchTicket = bootstrapTicket(bootstrap.result, sid, d.prepared)
					for _, o := range d.splitOpens {
						o.ticket = bootstrapTicket(bootstrap.result, sid, o.bid)
					}
				}
			} else if directory.err != nil {
				return nil, directory.err
			}
			views = nil
		}
		d.sessions = nil
		live := map[string]bool{}
		for _, s := range asMaps(m, "sessions") {
			sid := str(s, "session_id")
			if sid == "" {
				continue
			}
			live[sid] = true
			// A rename may already be visible in the directory before
			// its event arrives. Keep the label and revision together.
			if label, ok := s["label"].(string); ok && d.attached[sid] && label != str(d.views[sid], "label") {
				dirty[sid] = true
			}
			d.sessions = append(d.sessions, sid)
		}
		for id := range d.attached {
			if !live[id] {
				delete(d.attached, id)
				delete(d.views, id)
				delete(d.emptied, id)
			}
		}
		if !live[d.active] {
			d.active = ""
			if len(d.sessions) > 0 {
				d.active = d.sessions[0]
			}
		}
	}
	for _, sid := range d.sessions {
		if boot[sid] != nil && !dirty[sid] && !update {
			d.attached[sid], d.views[sid] = true, boot[sid]
		} else if !d.attached[sid] || reloadViews || dirty[sid] {
			requestView(sid)
		}
	}
	if err := d.exchange(views, 12*time.Second); err != nil {
		return nil, err
	}
	// The display loop can continue to send input during this snapshot.
	// Only publish new shortcuts here. Transport capabilities belong to
	// the connection and stay fixed until the next subscription.
	if keys != nil && keys.err == nil {
		d.config = publicKeyConfig(keys.result, d.keymapParams)
	}
	d.readHosts(hosts)
	sessions := []M{}
	blocks := map[string]M{}
	inspections := map[string]paneInspection{}
	for _, sid := range d.sessions {
		view := d.views[sid]
		var err error
		if q := queries[sid]; q != nil {
			view, err = q.result, q.err
			if err == nil && q.method == "session.attach" {
				d.clientID = str(view, "client_id")
				view = obj(view, "view")
				if str(view, "session_id") != sid {
					return nil, fmt.Errorf("inconsistent session attachment")
				}
				d.attached[sid] = true
			}
		}
		if err != nil {
			// A session may have disappeared after session.list.
			check, e := d.call("session.list", M{})
			if e != nil || findRow(check, "sessions", "session_id", sid) != nil {
				return nil, err
			}
			delete(d.attached, sid)
			delete(d.views, sid)
			delete(d.emptied, sid)
			d.refreshSoon()
			continue
		}
		d.trackEmptySession(sid, view, closed)
		d.views[sid] = view
		var v M
		if e := json.Unmarshal(encoded(view), &v); e != nil {
			return nil, e
		}
		for _, w := range asMaps(v, "windows") {
			wid := str(w, "window_id")
			if str(w, "label") == defaultLabel("Window", wid) {
				w["label"] = ""
			}
			for _, l := range asMaps(w, "layers") {
				l["layout"] = flattened(obj(l, "layout"))
				l["minimized"] = str(l, "state") == "minimized" || flag(l, "minimized", false)
				for _, b := range asMaps(l, "blocks") {
					bid := str(b, "block_id")
					if bid == "" {
						continue
					}
					blocks[bid] = b
					if closed[sid] || closed[wid] || closed[bid] {
						changed[bid] = true
						if d.restored == nil {
							d.restored = make(map[string]string)
						}
						d.restored[bid] = sid
					}
					if info, ok := early[bid]; ok && str(info.process.params, "session_id") == sid &&
						d.restored[bid] == "" && str(b, "creator_name") == terminal &&
						info.process.err == nil && info.title.err == nil && info.status.err == nil {
						inspections[bid] = info
					} else if changed[bid] || force || d.details[bid] == nil {
						inspections[bid] = metadata.inspect(sid, b)
					}
					b["session_id"] = sid
					b["window_id"] = wid
					b["layer_id"] = l["layer_id"]
					if str(b, "label") == defaultLabel("Block", bid) || (str(b, "label") == "shell" && str(b, "creator_name") == terminal) {
						b["label"] = ""
					}
				}
			}
		}
		sessions = append(sessions, v)
	}
	if !layoutFirst || !d.startMetadata(metadata, inspections) {
		if err := d.exchangeBounded(metadata, 12*time.Second, maxInspectionBatch); err != nil {
			return nil, err
		}
		d.applyInspections(inspections)
	}
	launch, created := d.launches[d.prepared]
	clear(d.launches)
	if q := d.launchTicket; created || q != nil {
		sid := launch.session
		if q != nil {
			sid = str(q.params, "session_id")
		}
		b := blocks[d.prepared]
		if !d.preparing(d.prepared) || str(b, "session_id") != sid ||
			str(b, "creator_name") != terminal || d.restored[d.prepared] != "" {
			d.cancelUpgrade()
		} else if q != nil && (q.err != nil || str(q.result, "ticket") == "") {
			// Keep the connection and request a fresh ticket at watch time.
			d.launchTicket = nil
		}
	}
	for bid, b := range blocks {
		maps.Copy(b, d.details[bid])
	}
	result := M{
		"type": "state", "public_bridge": true, "live_programs": true, "sizes_on_watch": true, "prepare_tab": true,
		"terminal_notifications": true,
		"state":                  M{"sessions": sessions, "active_session_id": d.active, "hosts": d.hosts}, "config": d.config,
	}
	if exits := d.prunePanes(blocks); len(exits) != 0 {
		result["successful_exits"] = exits
	}
	return result, nil
}

// The public bridge coalesces events. A short-lived terminal can disappear
// between two snapshots, leaving no exited block for the Mac to observe.
func (d *publicDesktop) prunePanes(blocks map[string]M) []string {
	var exits []string
	d.mu.Lock()
	defer d.mu.Unlock()
	for bid := range d.details {
		if blocks[bid] == nil {
			if num(d.exits[bid], "exit_code", -1) == 0 {
				exits = append(exits, bid)
			}
			delete(d.details, bid)
			delete(d.sizes, bid)
			delete(d.work, bid)
		}
	}
	return exits
}

// Only a single shell layout has a known terminal destination before the
// creation reply. Plugins and arbitrary split trees use the normal watch.
func launchOptions(method string, params M) M {
	switch method {
	case "session.create":
		windows := asMaps(params, "initial_windows")
		if len(windows) != 1 {
			return nil
		}
		params = windows[0]
	case "session.new_window", "session.new_split", "session.new_layer":
	default:
		return nil
	}
	block, ok := obj(params, "layout")["block"].(M)
	if !ok || first(str(block, "flavor"), terminal+".shell") != terminal+".shell" {
		return nil
	}
	return obj(block, "options")
}

// Start only the transport while the server is creating the shell. Redeem
// the ticket after AppKit has actually selected and measured this pane.
func (d *publicDesktop) layoutRequest(method string, params M) (M, error) {
	if method == "client.undo_close" {
		// The hints are local to this window. Undo always pops the
		// server's own stack, which may have expired or changed.
		result, err := d.request(method, M{})
		if err == nil {
			d.prepareUndo(params, result)
		}
		return result, err
	}
	if method == "saurus.close_empty_session" ||
		(method == "session.close_window" || method == "block.close") && len(list(params, "last_tab_blocks")) > 0 {
		return d.closeLastTab(method, params)
	}
	options := launchOptions(method, params)
	if source := str(params, "inherit_cwd_from"); source != "" && options != nil && str(options, "cwd") == "" {
		if cwd := str(d.details[source], "cwd"); cwd != "" {
			options["cwd"] = cwd
		}
	}
	if options == nil {
		return d.request(method, params)
	}
	var dial *terminalDial
	if flag(params, "focus", true) {
		dial = d.startTerminalDial()
	}
	result, err := d.request(method, params)
	bid := str(result, "block_id")
	if err != nil || bid == "" {
		if dial != nil {
			dial.cancel()
		}
		return result, err
	}
	if dial != nil {
		d.cancelUpgrade()
		d.upgrade, d.prepared, d.preparedAt = dial, bid, time.Now()
	}
	d.rememberLaunch(params, result, options)
	return result, nil
}

func (d *publicDesktop) rememberLaunch(params, result, options M) {
	// request records the resolved session in active for a focused launch.
	// An unfocused creation may belong to a different session.
	sid := str(result, "session_id")
	if sid == "" {
		if flag(params, "focus", true) {
			sid = d.active
		} else if requested := str(params, "session_id"); d.attached[requested] {
			sid = requested
		}
	}
	cwd := str(options, "cwd")
	if cwd == "~" {
		cwd = ""
	}
	if d.launches == nil {
		d.launches = map[string]terminalLaunch{}
	}
	d.launches[str(result, "block_id")] = terminalLaunch{session: sid, cwd: cwd}
}

// A session can include tickets for every window. Only prime displays for
// the window this desktop is restoring, even if another viewer switched tabs.
func (d *publicDesktop) prepareStartup(reply M, preferred string, firstDial *terminalDial) {
	sid := d.active
	view := bootstrapViews(reply)[sid]
	wid := first(preferred, str(view, "active_window_id"))
	if sid == "" || wid == "" {
		firstDial.cancel()
		return
	}
	window := findRow(view, "windows", "window_id", wid)
	zoom := str(window, "zoomed_block_id")
	tiledZoom := str(window, "tiled_zoomed_block_id")
	for _, layer := range asMaps(window, "layers") {
		if str(layer, "state") == "minimized" || flag(layer, "minimized", false) {
			continue
		}
		// A floating pane can sit above a zoomed tile. Keep both live,
		// without opening the splits hidden within either layer.
		selected := zoom
		if tiledZoom != "" && str(layer, "kind") == "tiled" {
			selected = tiledZoom
		} else if zoom != "" && findRow(layer, "blocks", "block_id", zoom) == nil {
			selected = ""
		}
		for _, block := range asMaps(layer, "blocks") {
			bid := str(block, "block_id")
			if bid == "" || selected != "" && selected != bid || str(block, "creator_name") != terminal ||
				d.previews[bid] != nil || d.streams[bid] != nil || len(d.previews) >= maxTerminalOpens {
				continue
			}
			q := bootstrapTicket(reply, sid, bid)
			if q == nil {
				continue
			}
			dial := firstDial
			if dial == nil {
				dial = d.startTerminalDial()
			}
			firstDial = nil
			d.primeDisplay(sid, bid, q, dial)
		}
	}
	if window != nil {
		d.rememberStartupTabs(sid, reply)
	}
	if firstDial != nil {
		firstDial.cancel()
	}
}

func (d *publicDesktop) primeDisplay(sid, bid string, q *controlQuery, dial *terminalDial) {
	p := &prefetchedPane{sid: sid, bid: bid, stop: make(chan struct{}), dial: dial, startup: q}
	d.keepPreview(p)
	time.AfterFunc(startupLifetime, p.expireStartup)
	go d.readAhead(p, str(q.result, "ticket"))
}

func (d *publicDesktop) subscribe(p M) (M, error) {
	d.startupTabs = startupTickets{}
	// Only the Mac's primary local socket supplies its saved host list.
	// Never follow directories advertised by secondary or network servers.
	trackHosts := flag(p, "local_hosts", false) && socketEndpoint(d.endpoint)
	d.hosts = []M{}
	d.mu.Lock()
	d.trackHosts, d.refreshHosts = trackHosts, false
	d.work = make(map[string]workReport)
	d.notices = nil
	if flag(p, "terminal_notifications", false) {
		d.notices = make(chan M, 32)
	}
	d.mu.Unlock()
	var batch controlBatch
	var label *controlQuery
	if name := initialClientLabel(str(p, "label")); name != "" {
		label = batch.add("client.set_label", M{"label": name})
	}
	startup := fields(p, "preferred_session_id attach_session_ids")
	// The desktop attaches every listed session. Its session subscriptions
	// already include detailed pane events. Server-wide client presence
	// would duplicate notifications for every CLI connection.
	startup["event_scope"] = "session"
	var firstDial *terminalDial
	var background []any
	if flag(p, "prepare_selected", false) {
		// Ticket requests apply to every pane of every attached session.
		// Restore the rest of the sidebar in the same round trip without
		// asking the server to issue unused tickets for those sessions.
		if ids := list(startup, "attach_session_ids"); len(ids) > 0 {
			preferred := str(startup, "preferred_session_id")
			for _, sid := range ids {
				if sid != preferred {
					background = append(background, sid)
				}
			}
			// Omitting the list lets the server select the preferred session
			// or its live replacement if that session closed while offline.
			delete(startup, "attach_session_ids")
		}
		// Upgrade a single socket during bootstrap. No ticket is redeemed
		// until the server identifies the selected session and window.
		startup["data_tickets"] = terminalTicketRequest()
		firstDial = d.startTerminalDial()
		defer func() {
			if firstDial != nil {
				firstDial.cancel()
			}
		}()
	}
	attached := batch.add("session.bootstrap", startup)
	var sidebar *controlQuery
	if len(background) > 0 {
		sidebar = batch.add("session.bootstrap", M{"event_scope": "session", "attach_session_ids": background})
	}
	params := M{"server_actions": "all"}
	if actions := list(p, "actions"); actions != nil {
		params["actions"] = actions
	}
	if defaults := list(p, "shortcut_defaults"); len(defaults) > 0 {
		params["defaults"] = []any{M{"name": desktopDefaultSource, "bindings": defaults}}
	}
	d.keymapParams = params
	keys := batch.add("client.keymap", params)
	var hosts *controlQuery
	if trackHosts {
		hosts = batch.add("hosts.list", M{})
	}
	if err := d.exchange(batch, 12*time.Second); err != nil {
		return nil, err
	}
	if label != nil && label.err != nil {
		return nil, label.err
	}
	if keys.err != nil && params["defaults"] != nil {
		// Keep action discovery available on older servers which do not
		// understand a Mac default or the defaults layer.
		delete(params, "defaults")
		keys.result, keys.err = d.call("client.keymap", params)
	}
	if keys.err == nil {
		d.readActions(keys.result)
	}
	d.readHosts(hosts)
	initial := attached.result
	if attached.err != nil {
		// Older public servers only support separate directory and view requests.
		var failure *requestError
		if !errors.As(attached.err, &failure) || !slices.Contains(
			[]string{"not_supported", "not_found", "unknown_method", "bad_request"}, failure.code) {
			return nil, attached.err
		}
		d.legacyBoot = true
		var err error
		initial, err = d.call("session.attach_all", M{"event_scope": "session"})
		if err != nil {
			return nil, err
		}
	} else if sidebar != nil && sidebar.err == nil && str(initial, "client_id") != "" &&
		str(initial, "client_id") == str(sidebar.result, "client_id") {
		// Keep the selected reply's directory and tickets authoritative.
		// Missing views are fetched by snapshot, as on a fresh connection.
		initial["attached_sessions"] = sidebar.result["attached_sessions"]
	}
	d.active = first(str(obj(obj(initial, "selected_session"), "session"), "session_id"), str(p, "preferred_session_id"))
	if firstDial != nil {
		d.prepareStartup(initial, str(p, "startup_window_id"), firstDial)
		firstDial = nil
	}
	if len(list(p, "attach_session_ids")) == 0 && attached.err == nil {
		if err := d.fetchStartupViews(initial); err != nil {
			return nil, err
		}
	}
	return d.readSnapshot(true, initial, flag(p, "layout_first", false))
}

func (d *publicDesktop) readActions(v M) {
	d.orderedWrites, d.orderedParts, d.orderedResizes = false, false, false
	rows := asMaps(v, "actions")
	for _, a := range rows {
		if str(a, "kind") == "block" {
			switch str(a, "name") {
			case terminal + ".write":
				d.orderedWrites = true
			case terminal + ".input":
				d.orderedParts = true
			case terminal + ".resize":
				d.orderedResizes = true
			}
		}
	}
	d.config = publicKeyConfig(v, d.keymapParams)
}
func (d *publicDesktop) refreshSoon() {
	d.mu.Lock()
	// Recovery after a stream closes or the configuration changes has
	// no complete list of affected sessions.
	d.refreshList, d.reloadViews = true, true
	d.mu.Unlock()
	d.signal()
}
func (d *publicDesktop) release(sid, bid string) {
	// The control connection owns the pane. Closing its data socket alone
	// leaves other viewers waiting for resize authority. A pane that has
	// already exited can no longer be disowned.
	_, _ = d.call("session.disown_block", M{"session_id": sid, "block_ids": []string{bid}})
}

// Only an actual pane change mutates shared focus. Send it before any
// following keys, but collect its replies off the input and display path.
type tabFocus struct {
	sid, bid               string
	requestID              any
	pending                *pendingBatch
	focus, screen, current *controlQuery
	candidate              *gridCandidate
}

func (d *publicDesktop) prepareTab(p M, changeFocus bool) (*tabFocus, error) {
	d.probedGrid = nil
	sid, _, bid, err := d.scope(p)
	if !d.preparing(bid) {
		d.cancelUpgrade()
	}
	if err != nil {
		return nil, err
	}
	prior := d.streams[bid]
	if prior == nil && networkEndpoint(d.endpoint) && bid != "" && !d.preparing(bid) && !d.background[bid].paused &&
		d.details[bid] != nil && d.details[bid]["plugin_methods"] == nil && d.details[bid]["step"] == nil &&
		!d.hasPreview(sid, bid) && (d.previews[bid] == nil || d.previews[bid].startup == nil) {
		// Start the upgrade during layout. The first measured watch probes
		// the screen in the same batch as its non-disruptive grid request.
		d.upgrade = d.startTerminalDial()
		d.prepared, d.preparedAt = bid, time.Now()
	}
	if !changeFocus {
		if prior == nil && d.upgrade == nil {
			d.prepareDisplay(sid, bid)
		}
		d.active = sid
		return nil, nil
	}
	var batch controlBatch
	f := &tabFocus{sid: sid, bid: bid}
	f.focus = batch.add("session.focus_block", M{"session_id": sid, "block_id": bid})
	if prior != nil {
		f.candidate = prior.candidate.Load()
		if f.candidate != nil {
			f.screen, f.current = batch.probeGrid(sid, bid)
		}
	}
	f.pending, err = d.sendBatch(batch)
	if err != nil {
		return nil, err
	}
	return f, nil
}

func (d *publicDesktop) finishFocus(f *tabFocus) (M, error) {
	if f.focus.err != nil {
		d.cancelUpgrade()
		return nil, f.focus.err
	}
	d.active = f.sid
	if f.candidate != nil && f.screen.err == nil && str(f.screen.result, "screen") == "alternate" &&
		f.current.err == nil && str(f.current.result, "owner") == f.candidate.owner {
		d.probedGrid, d.preparedAt = f.candidate, time.Now()
	}
	d.signal()
	return f.focus.result, nil
}

func (d *publicDesktop) preparing(bid string) bool {
	return d.upgrade != nil && d.prepared == bid && time.Since(d.preparedAt) < time.Second
}

func (d *publicDesktop) cancelUpgrade() {
	if d.selected != nil {
		d.selected.cancel()
		d.selected = nil
	}
	d.prepared = ""
	d.launchTicket = nil
	d.cancelSplitOpens()
	if d.upgrade != nil {
		d.upgrade.cancel()
		d.upgrade = nil
	}
}

func (s terminalSizeRequest) measured() bool {
	return s.cols >= 2 && s.cols <= 1024 && s.rows >= 2 && s.rows <= 512 && s.width > 0 && s.height > 0
}

// A measured terminal in the attached view can receive an addressed key
// while we wait for its display. Never speculate about a plugin, an old
// viewport or a pane which may have moved since the selection.
func (d *publicDesktop) measuredTerminal(sid, bid string) bool {
	if bid == "" || !d.attached[sid] || !d.sizes[bid].measured() ||
		d.restored[bid] != "" || flag(d.details[bid], "exited", false) {
		return false
	}
	for _, layer := range asMaps(windowFor(d.views[sid], bid), "layers") {
		if block := findRow(layer, "blocks", "block_id", bid); block != nil {
			return str(block, "creator_name") == terminal
		}
	}
	return false
}

func (d *publicDesktop) canTypeDuringOpen(opens []*terminalOpen, selected string, queued int) bool {
	if !d.orderedWrites || !d.orderedResizes || len(opens) == 0 || len(opens) > maxTerminalOpens {
		return false
	}
	for _, o := range opens {
		if selected != "" && selected != o.sid || (o.mode != "request" && o.mode != "interactive" && o.mode != "take") ||
			o.resize == nil || !d.measuredTerminal(o.sid, o.bid) {
			return false
		}
		queued += 3 // ticket, resize and ownership
		if o.mode == "interactive" {
			queued++ // screen mode
		}
	}
	return queued <= maxControlBatch
}

func (d *publicDesktop) takeUpgrade(o *terminalOpen) *controlQuery {
	if d.prepared != o.bid {
		return nil
	}
	defer d.cancelUpgrade()
	if !d.preparing(o.bid) || o.dial != nil {
		return nil
	}
	o.dial, d.upgrade = d.upgrade, nil
	return d.launchTicket
}

// Input may arrive before a mount receives its replies. Rex can service
// block.method in parallel with client.key, even on the same connection.
// Queue the initial grid on the same ordered path as live resizes and keys.
func (d *publicDesktop) sendMountBatch(batch controlBatch) (*pendingBatch, error) {
	if d.orderedWrites && d.orderedResizes {
		for _, q := range batch {
			if q.method != "block.method" || str(q.params, "method") != "resize" ||
				!d.measuredTerminal(str(q.params, "session_id"), str(q.params, "block_id")) {
				continue
			}
			q.method = "client.action"
			q.params = fields(q.params, "session_id block_id args")
			q.params["action"] = terminal + ".resize"
		}
	}
	return d.sendBatch(batch)
}

func (d *publicDesktop) watch(p M) (*gridHandoff, *mountBatch, error) {
	early := d.selected
	d.selected = nil
	defer func() {
		if early != nil {
			early.cancel()
		}
	}()
	var handoff *gridHandoff
	desired := map[string]bool{}
	for _, k := range list(p, "blocks") {
		if bid, ok := k.(string); ok {
			desired[bid] = true
		}
	}
	selected := str(p, "prefetch_session_id")
	visible := list(p, "visible_blocks")
	taking := list(p, "take_blocks")
	var retained []string
	background := backgroundPanes{}
	var planned []*terminalOpen
	for bid := range desired {
		parked, prior := d.background[bid], d.streams[bid]
		args := obj(obj(p, "sizes"), bid)
		// Restore the visible split first. Other visited tabs in the
		// selected session can read ahead until they become visible.
		// A move keeps the block ID, so verify its original session.
		offscreen := visible != nil && !slices.Contains(visible, any(bid)) &&
			bid != str(p, "interactive") && len(args) == 0
		if parked.session != "" && selected != "" && (selected != parked.session || offscreen) &&
			windowFor(d.views[parked.session], bid) != nil {
			background[bid] = parked
			continue
		}
		if prior != nil {
			background.retain(d.background, selected, prior.sid, bid)
		}
		var resize M
		if len(args) != 0 && prior == nil {
			var err error
			resize, err = d.inputParameters(M{"block_id": bid, "method": "resize", "args": args}, "")
			if err != nil {
				return nil, nil, err
			}
		}
		size := d.sizes[bid]
		interactive := bid == str(p, "interactive") && size.cols > 0 && size.rows > 0
		take := selected != "" && slices.Contains(taking, any(bid)) &&
			slices.Contains(visible, any(bid)) && d.measuredTerminal(selected, bid)
		if take && (prior != nil && prior.sid == selected || parked.paused && parked.session == selected && resize == nil) {
			// Retained views already have an agreed size. Claim them in
			// one request, independently of cancellable display restores.
			retained = append(retained, bid)
			interactive = false
		}
		if prior != nil && !interactive {
			continue
		}
		sid, _, _, e := d.scope(M{"block_id": bid})
		if e != nil {
			return nil, nil, e
		}
		mode := "request"
		if prior != nil {
			handoff = &gridHandoff{
				next: terminalOpen{sid: sid, bid: bid, mode: "take"},
				old:  prior, size: size, clientID: d.clientID, retiring: make(chan struct{}),
			}
			handoff.probed, handoff.probedAt = d.probedGrid, d.preparedAt
			d.probedGrid = nil
			continue
		}
		background.retain(d.background, selected, sid, bid)
		if take && resize != nil {
			mode = "take"
		} else if interactive {
			mode = "interactive"
		} else if parked.paused && parked.session == sid {
			// The existing control connection still owns the grid or is
			// waiting for it. Restore data without changing that order.
			mode = ""
		}
		planned = append(planned, &terminalOpen{sid: sid, bid: bid, mode: mode, resize: resize, clientID: d.clientID})
	}
	if len(retained) > 0 {
		// Send before the next key, even if a new selection supersedes the
		// pending display. The desktop loop drains the independent reply.
		if err := d.takeGrids(selected, retained); err != nil {
			return nil, nil, err
		}
	}
	// Send separate releases together. A stale block ID must not prevent
	// the remaining blocks in its session from relinquishing ownership.
	var changes controlBatch
	for bid, s := range d.streams {
		if !desired[bid] {
			delete(d.streams, bid)
			s.close()
			changes.add("session.disown_block", M{"session_id": s.sid, "block_ids": []string{bid}})
		} else if pane, hidden := background[bid]; hidden && d.background[bid].session != pane.session {
			// Switching sessions retires every terminal data channel from
			// the previous session. The control connection keeps ownership
			// and delivers activity, including the completion chime.
			delete(d.streams, bid)
			s.close()
			pane.paused = true
			background[bid] = pane
		}
	}
	for bid, pane := range d.background {
		if pane.paused && !desired[bid] {
			changes.add("session.disown_block", M{"session_id": pane.session, "block_ids": []string{bid}})
		}
	}
	d.background = background
	d.watched = desired
	d.notifyPaused = flag(p, "notify_paused", false)
	// Sibling streams can produce output before the first mount finishes
	// and enables ordinary prefetch for this session.
	d.noticeSession = selected
	var opens, promoted []*terminalOpen
	// Layout can now beat the first display greetings. A split may have a
	// mix of complete previews, pending greetings and ordinary fresh opens.
	groupStartup := len(planned) > 1 && handoff == nil && d.launchTicket == nil && early == nil &&
		d.canTypeDuringOpen(planned, selected, len(changes))
	for _, o := range planned {
		preview := d.previews[o.bid]
		if preview != nil {
			delete(d.previews, o.bid)
			resuming := preview.resume && o.mode == "" && o.resize == nil
			if preview.sid == o.sid && (o.resize != nil || resuming) &&
				(preview.startup == nil || d.restored[o.bid] == "" && d.sizes[o.bid].measured()) {
				stream, replay, alternate := preview.activate(d.sizes[o.bid], d.clientID)
				if stream != nil {
					d.streams[o.bid] = stream
					// The reader now queues subsequent bytes. Emit this replay
					// before the event loop can drain the queue.
					if err := d.encoder.Encode(M{"type": "replay", "block_id": o.bid, "data": replay}); err != nil {
						return nil, nil, err
					}
					if resuming {
						// Pausing the stream left the grid and its owner intact.
						continue
					}
					mode := "request"
					if o.mode == "take" || o.mode == "interactive" && alternate {
						mode = "take"
					}
					o.stream = stream
					o.grid = changes.add("block.method", o.resize)
					o.claim = o.own(&changes, mode)
					promoted = append(promoted, o)
					continue
				}
				// Transfer an in-flight startup greeting rather than opening
				// another connection when the Mac wins the race to layout.
				if preview.startup != nil && (groupStartup || len(planned) == 1 && len(changes) == 0 && handoff == nil) {
					if opening := preview.takeOpening(o); opening != nil {
						o.ticket, o.dial = preview.startup, preview.dial
						if groupStartup {
							o.opening = opening
							opens = append(opens, o)
							continue
						}
						o.queueGrid(&changes)
						pending, err := d.sendMountBatch(changes)
						if err != nil {
							preview.close()
							if stream := <-opening; stream != nil {
								stream.close()
							}
							return nil, nil, err
						}
						return nil, &mountBatch{opening: opening, pending: pending, restoring: planned, session: selected}, nil
					}
				}
				if resuming && len(planned) == 1 && len(changes) == 0 && handoff == nil {
					if opening := preview.takeOpening(o); opening != nil {
						return nil, &mountBatch{opening: opening, restoring: planned, session: selected}, nil
					}
				}
			}
			preview.close()
		}
		opens = append(opens, o)
	}
	// A paused pane still has an input path. Start restoring its data
	// socket off the desktop loop so typing doesn't wait for the snapshot.
	if len(opens) > 0 && len(changes) == 0 && handoff == nil &&
		!slices.ContainsFunc(opens, func(o *terminalOpen) bool { return o.mode != "" || o.resize != nil }) {
		return nil, &mountBatch{restoring: opens, session: selected, display: d.displayRestore(selected, opens)}, nil
	}
	if len(promoted) > 0 && len(opens) == 0 && handoff == nil && len(changes) <= maxControlBatch {
		pending, err := d.sendMountBatch(changes)
		if err != nil {
			return nil, nil, err
		}
		return nil, &mountBatch{pending: pending, panes: promoted}, nil
	}
	// Switching sessions can retire an old display at the same time as
	// opening a split. All releases address different panes from the opens.
	// Send them together before accepting the first keystroke. A new shell
	// with an existing ticket uses the overlapping launch greeting below.
	if handoff == nil && d.launchTicket == nil && d.canTypeDuringOpen(opens, selected, len(changes)) {
		if early != nil && len(opens) == 1 && opens[0].sid == early.sid && opens[0].bid == early.bid {
			close(early.measured)
			opens[0].selection = early
			opens[0].queueGrid(&changes)
			pending, err := d.sendMountBatch(changes)
			if err != nil {
				return nil, nil, err
			}
			m := &mountBatch{pending: pending, opening: early.ready, panes: promoted, restoring: opens, session: selected}
			early = nil // mountLaunch now owns the only receive on this channel.
			return nil, m, nil
		}
		for _, o := range opens {
			d.takeUpgrade(o)
		}
		d.queueGroup(&changes, opens)
		pending, err := d.sendMountBatch(changes)
		if err != nil {
			cancelGroup(opens)
			return nil, nil, err
		}
		return nil, &mountBatch{pending: pending, greeting: true, panes: promoted, restoring: opens, session: selected}, nil
	}
	if err := d.exchange(changes, 12*time.Second); err != nil {
		return nil, nil, err
	}
	firstErr := d.finishMounts(promoted)
	for group := range slices.Chunk(opens, maxTerminalOpens) {
		for _, o := range group {
			if q := d.takeUpgrade(o); q != nil && len(opens) == 1 && firstErr == nil && handoff == nil &&
				str(q.params, "session_id") == o.sid && str(q.params, "block_id") == o.bid &&
				(o.mode == "interactive" || o.mode == "request" || o.mode == "take") && o.resize != nil && d.sizes[o.bid].measured() {
				o.ticket = q
			}
		}
		if o := group[0]; o.ticket != nil {
			var batch controlBatch
			o.queueGrid(&batch)
			// Serialize the real measurement and ownership request before
			// the first keystroke. Neither waits for a display round trip.
			pending, err := d.sendMountBatch(batch)
			if err != nil {
				o.dial.cancel()
				return nil, nil, err
			}
			return nil, &mountBatch{pending: pending, restoring: group, session: selected}, nil
		}
		if err := d.prepareGroup(group); err != nil {
			return nil, nil, err
		}
		// A first visit can spend several round trips on the data socket.
		// Keep the ordered input path available once the whole visible
		// group has valid tickets, ownership replies and grid dimensions.
		if handoff == nil && firstErr == nil && len(group) == len(opens) &&
			!slices.ContainsFunc(group, func(o *terminalOpen) bool { return o.err != nil }) {
			return nil, &mountBatch{restoring: group, session: selected, greeting: true}, nil
		}
		d.greetGroup(group)
		if err := d.finishOpens(group); firstErr == nil {
			firstErr = err
		}
	}
	return handoff, nil, firstErr
}

func (d *publicDesktop) finishOpens(group []*terminalOpen) error {
	var firstErr error
	for _, o := range group {
		if o.err != nil {
			d.release(o.sid, o.bid)
			if firstErr == nil {
				firstErr = o.err
			}
			continue
		}
		d.listen(o.bid, o.stream)
	}
	return firstErr
}

type mountBatch struct {
	display   *displayRestore
	pending   *pendingBatch
	opening   <-chan *terminalStream
	greeting  bool
	panes     []*terminalOpen
	restoring []*terminalOpen
	session   string
	requestID any
}

func (m *mountBatch) run(r *publicClient) error {
	if m.display != nil {
		return m.restoreDisplays(r)
	}
	if m.greeting {
		if m.pending != nil {
			if err := r.receiveBatch(m.pending, 12*time.Second); err != nil {
				cancelGroup(m.restoring)
				return err
			}
			if err := r.finishGrid(m.restoring); err != nil {
				return err
			}
		}
		r.greetGroup(m.restoring)
		return nil
	}
	if m.pending != nil {
		if len(m.restoring) != 0 {
			return r.mountLaunch(m.restoring[0], m.pending, m.opening)
		}
		return r.receiveBatch(m.pending, 12*time.Second)
	}
	if m.opening != nil {
		if stream := <-m.opening; stream != nil {
			m.restoring[0].stream = stream
			return nil
		}
		// A failed speculative greeting can still use the regular mount.
	}
	for group := range slices.Chunk(m.restoring, maxTerminalOpens) {
		if err := r.openGroup(group); err != nil {
			return err
		}
	}
	return nil
}

// Only read immutable addresses while the worker populates ticket and stream.
func (m *mountBatch) restoringSession(bid string) string {
	if m != nil {
		for _, o := range m.restoring {
			if o.bid == bid {
				return o.sid
			}
		}
	}
	return ""
}

func (m *mountBatch) discard() {
	for _, o := range m.restoring {
		if o.stream != nil {
			o.stream.close()
		}
	}
}

func (d *publicDesktop) finishMounts(promoted []*terminalOpen) error {
	var firstErr error
	for _, o := range promoted {
		if o.grid.err != nil || o.claim.err != nil {
			delete(d.streams, o.bid)
			o.stream.close()
			d.release(o.sid, o.bid)
			if firstErr == nil {
				firstErr = errors.Join(o.grid.err, o.claim.err)
			}
		}
	}
	return firstErr
}

func (d *publicDesktop) queuePacket(packet streamPacket) error {
	select {
	case d.packets <- packet:
		return nil
	case <-d.stopped:
		return io.EOF
	}
}

func (d *publicDesktop) listen(bid string, stream *terminalStream) {
	stream.size = d.sizes[bid]
	stream.clientID = d.clientID
	d.streams[bid] = stream
	go func() {
		err := stream.read(func(replay bool, b []byte) error {
			return d.queuePacket(streamPacket{source: stream, id: bid, replay: replay, data: b})
		})
		d.queuePacket(streamPacket{source: stream, id: bid, err: err})
	}()
}

// A late preview must not hold the user's next key. The path picker
// and Quick Look can send many independent reads for a single pane.
func desktopRead(p M) bool {
	switch str(p, "method") {
	case "size":
		return true
	case "list_dir":
		limit := num(obj(p, "args"), "limit", 0)
		return str(p, "block_id") != "" && limit > 0 && limit <= 2000
	case "blob_read":
		// Canvas can seek to the last page of an older server's capture.
		// A specific blob ID keeps an overlapping capture independent.
		a := obj(p, "args")
		limit := num(a, "max_bytes", 0)
		return str(p, "block_id") != "" && num(a, "id", 0) > 0 && num(a, "offset", -1) >= 0 &&
			limit > 0 && limit <= 512<<10
	case "format":
		a := obj(p, "args")
		limit := num(a, "max_bytes", 0)
		area := obj(a, "area")
		return str(p, "block_id") != "" && str(a, "format") == "vt" && limit > 0 && limit <= 512<<10 &&
			len(obj(area, "from")) != 0 && len(obj(area, "to")) != 0
	}
	return false
}

// Terminal replies use the desktop queue so the bridge can still relay
// output and client prompts while an input acknowledgement is pending.
func interactiveWrite(p M) bool {
	switch str(p, "method") {
	case "write", "input", "resize", "set_theme":
		return true
	}
	return false
}

func (d *publicDesktop) inputParameters(p M, watchedSID string) (M, error) {
	sid, bid := watchedSID, str(p, "block_id")
	if sid == "" {
		var err error
		sid, _, bid, err = d.scope(p)
		if err != nil {
			return nil, err
		}
	}
	args, err := blockParameters(sid, bid, p)
	if err == nil && str(p, "method") == "resize" {
		a := obj(args, "args")
		// A live resize may overlap snapshot's removal of closed panes.
		d.mu.Lock()
		defer d.mu.Unlock()
		d.sizes[bid] = terminalSizeRequest{
			cols: int(num(a, "columns", 0)), rows: int(num(a, "rows", 0)),
			width: int(num(a, "cell_width_px", 0)), height: int(num(a, "cell_height_px", 0)),
		}
	}
	return args, err
}

func (r *publicClient) desktopBridge(input io.Reader, output io.Writer, desktopRecovery bool) error {
	d := &publicDesktop{publicClient: r, details: map[string]M{}, sizes: map[string]terminalSizeRequest{}, streams: map[string]*terminalStream{}, packets: make(chan streamPacket, 64), stopped: make(chan struct{})}
	defer func() {
		d.cancelUpgrade()
		close(d.stopped)
		for _, p := range d.previews {
			p.close()
		}
		for _, s := range d.streams {
			s.close()
		}
	}()
	enc := json.NewEncoder(output)
	d.encoder = enc
	var subscription *desktopSubscription
	sendState := func(msg M) error {
		if subscription != nil {
			msg = subscription.next(newDesktopFrame(msg), "")
		}
		return enc.Encode(msg)
	}
	incoming := make(chan M, 256)
	deferred := make(chan M, 1)
	go func() {
		defer close(incoming)
		dec := json.NewDecoder(input)
		for {
			var m M
			if dec.Decode(&m) != nil {
				return
			}
			select {
			case incoming <- m:
			case <-d.stopped:
				return
			}
		}
	}()
	// Snapshots and handoffs share one control reader. While one is pending,
	// writes to watched terminals and replies on the desktop queue can flow.
	var refreshed chan struct{}
	var published map[string]M
	var tabs refreshTabs
	var state M
	var refreshErr error
	var handoff *gridHandoff
	var mounting *mountBatch
	var focusing *tabFocus
	var due, awaitingMount <-chan time.Time
	waitForPreview := func(bid string) {
		// Do not let a title refresh delay a local replay by a full RTT.
		if awaitingMount == nil && d.hasPreview(d.active, bid) {
			awaitingMount = time.After(100 * time.Millisecond)
		}
	}
	startRefresh := func() {
		due = nil
		// Snapshot replaces entries in views. The previous, immutable
		// views still describe the dividers currently drawn by AppKit.
		published = maps.Clone(d.views)
		tabs = d.refreshTargets()
		refreshed = make(chan struct{})
		go func(done chan struct{}) {
			state, refreshErr = d.snapshot(false, nil)
			close(done)
		}(refreshed)
	}
	finishRefresh := func() error {
		if refreshed == nil {
			return nil
		}
		<-refreshed
		refreshed = nil
		if sid := tabs.prepared; sid != "" && d.attached[sid] {
			d.active = sid
			obj(state, "state")["active_session_id"] = sid
		}
		tabs = refreshTabs{}
		published = nil
		if f := focusing; f != nil {
			focusing = nil
			if refreshErr != nil {
				return refreshErr
			}
			answer, err := d.finishFocus(f)
			if err == nil {
				waitForPreview(f.bid)
			}
			return replyDesktop(enc, f.requestID, answer, err)
		}
		if m := mounting; m != nil {
			mounting = nil
			if refreshErr != nil {
				m.discard()
				return refreshErr
			}
			if len(m.restoring) > 0 {
				if m.display != nil && m.display.firstActive != "" {
					for _, o := range m.restoring {
						if o.bid == m.display.firstActive && o.stream != nil {
							o.stream.initialGrid = make(chan bool, 1)
						}
					}
				}
				err := d.finishMounts(m.panes)
				if openErr := d.finishOpens(m.restoring); err == nil {
					err = openErr
				}
				if err == nil {
					if e := d.prefetch(m.session); e != nil {
						return e
					}
				}
				return replyDesktop(enc, m.requestID, nil, err)
			}
			return replyDesktop(enc, m.requestID, nil, d.finishMounts(m.panes))
		}
		if h := handoff; h != nil {
			handoff = nil
			if h.retired() {
				delete(d.streams, h.next.bid)
				if h.next.stream != nil {
					h.next.stream.awaitingReplay = h.reconnect
					d.listen(h.next.bid, h.next.stream)
				} else {
					d.release(h.next.sid, h.next.bid)
				}
			}
			if h.reconnect {
				if h.next.err != nil {
					return fmt.Errorf("reopen terminal: %w", h.next.err)
				}
				return nil
			}
			return replyDesktop(enc, h.requestID, nil, h.next.err)
		}
		if refreshErr != nil {
			return refreshErr
		}
		hasTicket := d.launchTicket != nil
		d.primeRestoredSplit()
		if err := d.restoreStreams(); err != nil {
			return err
		}
		err := sendState(state)
		state = nil
		if err == nil && hasTicket {
			// Give AppKit one layout pass to deliver the measured watch.
			// A startup title change should not impose another round trip.
			awaitingMount = time.After(100 * time.Millisecond)
		}
		if err == nil && d.previewSession != "" {
			// A tab can move, close or appear while selection stays put.
			return d.prefetch(d.previewSession)
		}
		return err
	}
	defer func() {
		if refreshed != nil {
			if mounting != nil && mounting.display != nil {
				mounting.display.cancel()
			}
			r.conn.Close()
			<-refreshed
			if mounting != nil {
				mounting.discard()
			}
			if handoff != nil && handoff.next.stream != nil {
				handoff.next.stream.close()
			}
		}
	}()
	pending := map[string]any{}
	writes := map[string]pendingWrite{}
	// Keep UI focus changes in wire order. Only explicit terminal input
	// may pass this queue, never another layout change or an implicit target.
	selections := make(chan M, maxControlBatch)
	var holdSelection, barrier, editingTabs bool
	var stalled <-chan time.Time
	for {
		requests := incoming
		if len(deferred) != 0 {
			requests = deferred
		}
		if len(selections) > 0 {
			if refreshed == nil && canDispatchSelection(writes) {
				requests = selections
				holdSelection = false
			} else if holdSelection || len(selections) == cap(selections) {
				requests = nil
			}
		}
		if barrier || len(writes) >= maxControlBatch || len(pending) >= 96 {
			requests = nil
		}
		changes, schedule := d.changed, due
		var inspected <-chan error
		if d.startup != nil {
			inspected = d.startup.ready
			changes, schedule = nil, nil
		}
		// Publishing a partially moved range would clear the selection.
		// The control reader still records all invalidations during the edit.
		if refreshed != nil || awaitingMount != nil || len(selections) != 0 || editingTabs {
			changes, schedule = nil, nil
		}
		select {
		case err := <-inspected:
			if err := d.finishMetadata(err); err != nil {
				return err
			}
		case <-awaitingMount:
			awaitingMount = nil
		case <-stalled:
			if editingTabs {
				return fmt.Errorf("tab edit timed out")
			}
			return fmt.Errorf("terminal input timed out")
		case notice := <-d.notices:
			if err := enc.Encode(notice); err != nil {
				return err
			}
		case m := <-d.desktop:
			if str(m, "type") == "response" {
				id := str(m, "id")
				if strings.HasPrefix(id, "desktop:take:") {
					if m["error"] != nil {
						// A close or transfer raced the selection.
						d.signal()
					}
					continue
				}
				if d.prefetchReply(id, m) {
					continue
				}
				original, ok := pending[id]
				if !ok {
					return fmt.Errorf("unknown desktop response")
				}
				delete(pending, id)
				m["id"] = original
				if write, ok := writes[id]; ok {
					delete(writes, id)
					if edit := write.tab; edit != nil && m["error"] == nil {
						if edit.focus {
							d.active = edit.destination
						}
						d.signal()
					}
					if len(writes) == 0 {
						barrier, editingTabs, stalled = false, false, nil
					} else {
						stalled = time.After(12 * time.Second)
					}
					if write.ordered && m["error"] == nil {
						m["payload"] = obj(obj(m, "payload"), "result")
					}
					if p := write.preview; p != nil && d.previews[p.bid] == p {
						if m["error"] != nil || num(obj(m, "payload"), "bytes_written", 0) == 0 {
							delete(d.previews, p.bid)
							p.close()
						} else {
							p.waitingInput = false
							d.startPreview(p)
						}
					}
					if len(write.receipts) > 0 {
						if err := acknowledgeWrites(enc, m, write.receipts); err != nil {
							return err
						}
						continue
					}
				}
			}
			if err := enc.Encode(m); err != nil {
				return err
			}
		case <-d.closed:
			return d.readError
		case <-changes:
			// A focused launch already identifies the new pane. Request its
			// view and ticket immediately. Keep batching ordinary status changes.
			if _, created := d.launches[d.prepared]; created && d.preparing(d.prepared) {
				startRefresh()
			} else if due == nil {
				due = time.After(16 * time.Millisecond)
			}
		case <-schedule:
			startRefresh()
		case <-refreshed:
			if err := finishRefresh(); err != nil {
				return err
			}
		case chunk := <-d.packets:
			if chunk.unseen != nil {
				if err := d.notePreviewOutput(chunk.unseen); err != nil {
					return err
				}
				continue
			}
			if chunk.preview != nil {
				if err := d.showInputPreview(chunk.preview); err != nil {
					return err
				}
				continue
			}
			if d.streams[chunk.id] != chunk.source || handoff != nil && handoff.old == chunk.source && handoff.retired() {
				continue
			}
			if chunk.err != nil {
				if err := finishRefresh(); err != nil {
					return err
				}
				if d.streams[chunk.id] != chunk.source {
					continue
				}
				if d.pendingClose(chunk.source.sid, chunk.id) {
					// A close already releases the grid and schedules a view
					// refresh. Keep the watch in case Undo beats the snapshot.
					delete(d.streams, chunk.id)
					continue
				}
				if chunk.source.canReopen(chunk.err) {
					handoff = &gridHandoff{
						old: chunk.source, reconnect: true, retiring: make(chan struct{}),
						next: terminalOpen{sid: chunk.source.sid, bid: chunk.id},
					}
					refreshed = make(chan struct{})
					go handoff.run(d.publicClient, refreshed)
					continue
				}
				delete(d.streams, chunk.id)
				d.release(chunk.source.sid, chunk.id)
				if !websocket.IsCloseError(chunk.err, 1000, 1001, 4000) && !errors.Is(chunk.err, io.EOF) {
					return fmt.Errorf("terminal stream: %w", chunk.err)
				}
				d.refreshSoon()
				continue
			}
			// Detach only the data socket. State, completion events and
			// size ownership belong to the control connection. Removing
			// the source first fences both late output and the close error.
			if !chunk.replay && (handoff == nil || handoff.old != chunk.source) {
				if paused, first := d.background.pause(chunk.id, len(chunk.data)); paused {
					delete(d.streams, chunk.id)
					chunk.source.close()
					// Control and data travel on different sockets. A completion
					// can precede the last burst. A pending refresh will reconcile
					// the preview set itself once its metadata is available.
					if refreshed == nil && d.completedPane == chunk.id {
						if err := d.prefetch(d.previewSession); err != nil {
							return err
						}
					}
					if first && d.notifyPaused {
						if err := enc.Encode(M{"type": "saurus.background_output", "block_id": chunk.id}); err != nil {
							return err
						}
					}
					continue
				}
			}
			kind := "output"
			if chunk.replay {
				chunk.source.awaitingReplay = false
				kind = "replay"
			}
			if err := enc.Encode(M{"type": kind, "block_id": chunk.id, "data": chunk.data}); err != nil {
				return err
			}
		case msg, ok := <-requests:
			if !ok {
				return nil
			}
			if desktopRecovery && str(msg, "type") == "saurus.disconnect" {
				gracefulClose(r.conn)
				return nil
			}
			method, p := str(msg, "method"), obj(msg, "payload")
			if d.startup != nil && (method == "saurus.subscribe" || method == "saurus.state" || str(p, "inherit_cwd_from") != "") {
				if err := d.finishMetadata(<-d.startup.ready); err != nil {
					return err
				}
			}
			// An addressed reply completes a server-initiated call. Rex
			// queues the next action behind it, so do not wait for a
			// display snapshot or a pane activation to finish first.
			if method == "client.reply" && str(p, "call_id") != "" {
				id, err := d.sendControl("desktop:", method, p)
				if err != nil {
					return err
				}
				pending[id] = msg["id"]
				continue
			}
			// Explicitly addressed input messages share Rex's ordered queue
			// with client.action writes. Do not wait a round trip per event
			// or resolve the pane again after a tab switch.
			kind := str(obj(p, "event"), "type")
			orderedEvent := d.orderedWrites && str(p, "block_id") != "" && str(p, "session_id") != "" &&
				(method == "client.key" || method == "block.event" && (kind == "key" || kind == "mouse" || kind == "wheel" || kind == "focus"))
			bid := str(p, "block_id")
			if published != nil && canDispatchSelection(writes) {
				if handled, err := tabs.selectTab(d, msg, selections); err != nil {
					return err
				} else if handled {
					continue
				}
			}
			watchedSID := mounting.restoringSession(bid)
			selectedSID := tabs.target(bid)
			if selectedSID != "" {
				watchedSID = selectedSID
			}
			if s := d.streams[bid]; s != nil {
				watchedSID = s.sid
			}
			ordered := method == "block.method" && d.orderedInput(p, watchedSID)
			// AppKit sends preparation, visibility and activation separately.
			// A newer visibility change supersedes only an unfinished display
			// and its activations. Never skip a focus edit or a measurement.
			replacing := false
			if mounting != nil && mounting.display != nil && requests != selections &&
				len(selections) == mounting.display.activations && canDispatchSelection(writes) {
				if method == "saurus.prepare_tab" && d.canPrepareParked(p) {
					_, err := d.prepareTab(p, false)
					if e := replyDesktop(enc, msg["id"], M{}, err); e != nil {
						return e
					}
					continue
				}
				if method == "saurus.watch" && d.replacesDisplay(p, mounting) {
					mounting.display.cancel()
					<-refreshed
					if refreshErr != nil {
						return refreshErr
					}
					if err := d.parkDisplay(mounting, selections); err != nil {
						return err
					}
					mounting, refreshed = nil, nil
					replacing = true
				}
			}
			if requests != selections && (refreshed != nil || len(writes) > 0) && d.liveSelection(method, p, mounting) {
				if method == "saurus.watch" && mounting != nil && mounting.display != nil &&
					mounting.restoringSession(str(p, "interactive")) == mounting.session {
					if len(selections) == 0 {
						mounting.display.firstActive = str(p, "interactive")
					}
					mounting.display.activations++
				}
				selections <- msg
				continue
			}
			liveInput := method == "block.method" && watchedSID != "" && first(str(p, "session_id"), watchedSID) == watchedSID &&
				(str(p, "method") == "write" || str(p, "method") == "input")
			if requests != selections && len(selections) > 0 && !orderedEvent && !liveInput {
				deferred <- msg
				holdSelection = true
				continue
			}
			if method == "session.close_window" || method == "session.move_window" || method == "session.transfer_window" {
				if err := finishRefresh(); err != nil {
					return err
				}
				if edit, args := d.queuedTabEdit(method, p, writes); edit != nil {
					id, err := d.sendControl("desktop:", method, args)
					if err != nil {
						return err
					}
					pending[id] = msg["id"]
					writes[id] = pendingWrite{tab: edit}
					editingTabs = true
					if stalled == nil {
						stalled = time.After(12 * time.Second)
					}
					continue
				}
			}
			if method == "session.resize_pane" && d.streams[bid] != nil &&
				(refreshed == nil || published != nil) && canPassDivider(str(p, "split_id"), writes) {
				views := published
				if views == nil {
					views = d.views
				}
				if args := liveDivider(views, watchedSID, p); args != nil {
					id, err := d.sendControl("desktop:", method, args)
					if err != nil {
						return err
					}
					pending[id] = msg["id"]
					writes[id] = pendingWrite{divider: str(p, "split_id")}
					if stalled == nil {
						stalled = time.After(12 * time.Second)
					}
					continue
				}
			}
			if requests != selections && !replacing && len(writes) > 0 && !canPassWrites(method, p, ordered || orderedEvent, writes) {
				deferred <- msg
				barrier = true
				continue
			}
			if orderedEvent {
				id, err := d.sendControl("desktop:", method, p)
				if err != nil {
					return err
				}
				pending[id] = msg["id"]
				continue
			}
			readOnly := method == "block.method" && desktopRead(p)
			liveResize := ordered && str(p, "method") == "resize" && published != nil
			if refreshed == nil || method != "block.method" || first(str(p, "session_id"), watchedSID) != watchedSID ||
				(str(p, "method") != "write" && str(p, "method") != "input" && !readOnly && !liveResize) {
				watchedSID = ""
			}
			if watchedSID == "" {
				if err := finishRefresh(); err != nil {
					return err
				}
			}
			var answer M
			var err error
			switch method {
			case "client.action", "client.perform", "block.method":
				input := method == "block.method"
				if input && !readOnly && !interactiveWrite(p) {
					answer, err = d.request(method, p)
					break
				}
				if !input && len(pending) >= 64 {
					err = fmt.Errorf("too many pending desktop calls")
					break
				}
				args := p
				if input {
					args, err = d.inputParameters(p, watchedSID)
				} else if method == "client.action" {
					args, err = d.actionParameters(p)
				}
				if err != nil {
					break
				}
				var receipts []writeReceipt
				if input {
					receipts = collectWrites(msg, args, incoming, deferred)
				}
				if ordered {
					// Rex serializes client.action in arrival order. Queue
					// measured grid changes alongside the keys that follow them.
					method = "client.action"
					args["action"] = terminal + "." + str(args, "method")
					delete(args, "method")
				}
				id, sendErr := d.sendControl("desktop:", method, args)
				if sendErr != nil {
					return sendErr
				}
				pending[id] = msg["id"]
				var preview *prefetchedPane
				if input && selectedSID == "" && str(p, "method") == "write" && d.notifyPaused && d.background[bid].paused {
					preview, err = d.previewInput(str(args, "session_id"), bid, str(obj(args, "args"), "data"))
					if err != nil {
						return err
					}
				}
				// A pre-mount theme can travel alongside the handshake.
				// Older hosts still need a reply before each subsequent resize.
				if input && !readOnly && (d.streams[str(p, "block_id")] != nil || str(p, "method") != "set_theme") {
					write := pendingWrite{ordered: ordered, typing: liveInput && ordered, receipts: receipts, preview: preview}
					if str(p, "method") == "resize" && refreshed == nil && d.launchTicket != nil && d.preparing(d.prepared) &&
						bid != d.prepared && d.streams[bid] != nil {
						write.launch = d.prepared
					}
					writes[id] = write
					barrier = !ordered && write.launch == ""
					if stalled == nil {
						stalled = time.After(12 * time.Second)
					}
				}
				continue
			case "session.focus_block", "saurus.prepare_tab":
				focusing, err = d.prepareTab(p, method == "session.focus_block")
				if focusing != nil {
					focusing.requestID = msg["id"]
					refreshed = make(chan struct{})
					go func(f *tabFocus, done chan struct{}) {
						refreshErr = d.receiveBatch(f.pending, 12*time.Second)
						close(done)
					}(focusing, refreshed)
					continue
				}
				if err == nil {
					answer = M{}
					waitForPreview(bid)
				}
			case "saurus.subscribe":
				state, e := d.subscribe(p)
				if e != nil {
					return e
				}
				subscription = nil
				if flag(p, "state_deltas", false) {
					subscription = &desktopSubscription{}
				}
				if e = sendState(state); e != nil {
					return e
				}
			case "server.config_reload":
				answer, err = d.call(method, M{})
				if err == nil {
					d.mu.Lock()
					d.refreshKeys = true
					d.mu.Unlock()
					d.refreshSoon()
				}
			case "saurus.watch":
				if d.launchTicket == nil || obj(p, "sizes")[d.prepared] != nil {
					awaitingMount = nil
				}
				var h *gridHandoff
				h, mounting, err = d.watch(p)
				sid := str(p, "prefetch_session_id")
				if err == nil {
					restoring := mounting != nil && len(mounting.restoring) > 0
					// Cancel the old session now. Only read-ahead using tickets
					// already in hand can overlap an unfinished mount.
					if restoring && sid != d.previewSession {
						if e := d.prefetch(""); e != nil {
							return e
						}
					}
					d.startSiblingTabs(sid)
					if !restoring {
						if e := d.prefetch(sid); e != nil {
							return e
						}
					}
				}
				if mounting != nil {
					mounting.requestID = msg["id"]
					refreshed = make(chan struct{})
					go func(m *mountBatch, done chan struct{}) {
						refreshErr = m.run(d.publicClient)
						close(done)
					}(mounting, refreshed)
					continue
				}
				if err == nil && h != nil {
					handoff = h
					h.requestID = msg["id"]
					refreshed = make(chan struct{})
					go h.run(d.publicClient, refreshed)
					continue
				}
			case "saurus.state":
				answer, err = d.snapshot(true, nil)
				if err == nil {
					err = d.restoreStreams()
				}
			default:
				answer, err = d.layoutRequest(method, p)
				if err == nil && (strings.HasPrefix(method, "session.") || method == "block.close" || method == "client.undo_close") {
					d.signal()
				}
			}
			if err := replyDesktop(enc, msg["id"], answer, err); err != nil {
				return err
			}
		}
	}
}

func replyDesktop(enc *json.Encoder, id any, answer M, err error) error {
	response := M{"type": "response", "id": id, "payload": answer}
	if err != nil {
		response["error"] = M{"message": err.Error()}
		if failure, ok := err.(*requestError); ok {
			response["error"] = M{"code": failure.code, "status": failure.status, "message": failure.message}
		}
	}
	return enc.Encode(response)
}

func (r *publicClient) attachTTY(p M) error {
	sid, _, bid, e := r.scope(p)
	if e != nil {
		return e
	}
	if bid == "" {
		return fmt.Errorf("no focused terminal")
	}
	if _, e = r.call("session.own_block", M{"session_id": sid, "block_ids": []string{bid}, "mode": "request"}); e != nil {
		return e
	}
	resize := func() error {
		cols, rows, err := term.GetSize(0)
		if err != nil {
			return err
		}
		if cols > 0 && rows > 0 {
			_, err = r.terminal(sid, bid, "resize", M{"columns": cols, "rows": rows})
		}
		return err
	}
	if e = resize(); e != nil {
		return e
	}
	stream, e := r.openTerminal(sid, bid)
	if e != nil {
		return e
	}
	defer stream.close()
	old, e := term.MakeRaw(0)
	if e != nil {
		return e
	}
	defer term.Restore(0, old)
	done := make(chan error, 1)
	go func() {
		done <- stream.read(func(_ bool, data []byte) error { _, err := os.Stdout.Write(data); return err })
	}()
	resizeSignal := make(chan os.Signal, 1)
	signal.Notify(resizeSignal, syscall.SIGWINCH)
	defer signal.Stop(resizeSignal)
	keys := make(chan string)
	go func() {
		defer close(keys)
		for {
			buf := make([]byte, 4096)
			n, err := os.Stdin.Read(buf)
			if n > 0 {
				keys <- string(buf[:n])
			}
			if err != nil {
				return
			}
		}
	}()
	for {
		select {
		case <-r.closed:
			return r.readError
		case err := <-done:
			if websocket.IsCloseError(err, 1000, 1001, 4000) {
				return nil
			}
			return err
		case <-resizeSignal:
			if err := resize(); err != nil {
				return err
			}
		case v, ok := <-keys:
			if !ok {
				return nil
			}
			text, _, stop := strings.Cut(v, "\x1d")
			if text != "" {
				if _, e = r.terminal(sid, bid, "write", M{"data": text}); e != nil {
					return e
				}
			}
			if stop {
				return nil
			}
		}
	}
}
