package main

// Client for servers that speak the public Rex API and do not implement our
// local UI extensions. Control calls share one serialized writer. The reader keeps
// receiving events while a request is in flight (including a rapid PTY exit).
import (
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"strings"
	"sync"
	"time"
)

const asyncPrefix = "async:"

type publicClient struct {
	apiRevision int
	conn        *websocket.Conn
	endpoint    string
	responses   chan M
	desktop     chan M
	notices     chan M
	closed      chan struct{}
	changed     chan struct{}
	writeMu     sync.Mutex
	// A pending display ticket or startup inspection must never enter
	// the next foreground control batch. Each destination is buffered.
	asyncReplies sync.Map // request ID -> chan M
	seq          int
	readError    error
	active       string
	attached     map[string]bool
	views        map[string]M
	// Events are coalesced by session, not discarded during reconciliation.
	mu           sync.Mutex
	revisions    map[string]bool
	createdIDs   map[string]bool
	closedIDs    map[string]bool
	refreshList  bool
	refreshKeys  bool
	trackHosts   bool
	refreshHosts bool
	reloadViews  bool
	metadata     map[string]bool
	foregrounds  map[string]foregroundChange
	work         map[string]workReport
	exits        map[string]M
	exitOrder    []string
	script       *Runtime

	legacyActionCaller string
}

func publicConnection(c *websocket.Conn, host string) *publicClient {
	r := &publicClient{conn: c, endpoint: host, closed: make(chan struct{}), responses: make(chan M, maxInspectionBatch), desktop: make(chan M, 128), changed: make(chan struct{}, 1), attached: map[string]bool{}, views: map[string]M{}, revisions: map[string]bool{}, metadata: map[string]bool{}, exits: map[string]M{}}
	c.SetReadLimit(maxMessageBytes)
	go r.read()
	return r
}
func (r *publicClient) read() {
	defer close(r.closed)
	for {
		var msg M
		if err := r.conn.ReadJSON(&msg); err != nil {
			r.readError = err
			return
		}
		// Calls which can suspend for user input must not block delivery of
		// the prompt itself, or of replies sent from the same connection.
		kind := str(msg, "type")
		if kind == "response" && strings.HasPrefix(str(msg, "id"), asyncPrefix) {
			if reply, ok := r.asyncReplies.LoadAndDelete(str(msg, "id")); ok {
				reply.(chan M) <- msg
			}
			continue
		}
		event := str(obj(msg, "payload"), "type")
		if kind == "response" && strings.HasPrefix(str(msg, "id"), "desktop:") || kind == "event" && (event == "client_prompt_requested" || event == "client_prompt_ended" || event == "client_perform_requested" || event == "client_call_requested") {
			select {
			case r.desktop <- msg:
			default:
				r.readError = fmt.Errorf("desktop event queue full")
				return
			}
			continue
		}
		switch str(msg, "type") {
		case "response":
			select {
			case r.responses <- msg:
			default:
				r.readError = fmt.Errorf("unexpected extra control reply")
				return
			}
		case "event":
			r.event(obj(msg, "payload"))
		}
	}
}
func (r *publicClient) signal() {
	select {
	case r.changed <- struct{}{}:
	default:
	}
}
func (r *publicClient) event(e M) {
	frame := e
	name, p := str(e, "type"), obj(e, "payload")
	sid := str(p, "session_id")
	sessionEvent := name == "session_event"
	if sessionEvent {
		e = obj(p, "event")
		name, p = str(e, "type"), obj(e, "payload")
	}
	bid := str(p, "block_id")
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.script != nil {
		r.script.publishPublic(sid, name, p, sessionEvent)
	}
	// A close and Undo can both arrive before the desktop refreshes.
	// A matching ID in the next view no longer guarantees a live stream.
	if r.closedIDs != nil {
		switch name {
		case "session_destroyed":
			r.closedIDs[sid] = true
		case "window_closed":
			r.closedIDs[str(p, "window_id")] = true
		case "block_closed":
			r.closedIDs[bid] = true
		}
	}
	switch name {
	case "hosts_changed":
		if !r.trackHosts || sessionEvent {
			return
		}
		r.refreshHosts = true
	case "keymap_changed":
		r.refreshKeys = true
	case "session_created":
		r.refreshList = true
		if id := str(obj(p, "session"), "session_id"); id != "" && !sessionEvent && len(r.createdIDs) < maxControlBatch {
			if r.createdIDs == nil {
				r.createdIDs = make(map[string]bool)
			}
			r.createdIDs[id] = true
		}
	case "session_destroyed":
		r.refreshList = true
		delete(r.createdIDs, sid)
	case "session_moved":
		r.refreshList = true
	case "session_label_changed", "session_state_changed":
		r.refreshList = true
		if sid != "" {
			r.revisions[sid] = true
		} else {
			r.reloadViews = true
		}
	case "window_created", "window_closed", "window_label_changed", "block_created", "block_closed", "block_label_changed", "active_window_changed", "session_view_changed":
		if name == "block_closed" {
			delete(r.work, bid)
		}
		if sid != "" {
			r.revisions[sid] = true
		}
	case "block_event":
		switch str(p, "name") {
		case "desktop_notification":
			// These are transient. Never queue a snapshot or block the
			// control reader behind a slow notification consumer.
			if sessionEvent && r.notices != nil && str(p, "creator_name") == terminal {
				select {
				case r.notices <- M{"type": "event", "payload": frame}:
				default:
				}
			}
			return
		case "child_exited":
			r.revisions[sid] = true
			if _, ok := r.exits[bid]; !ok {
				r.exitOrder = append(r.exitOrder, bid)
			}
			if len(r.exitOrder) > 512 {
				delete(r.exits, r.exitOrder[0])
				r.exitOrder = r.exitOrder[1:]
			}
			r.exits[bid] = obj(p, "payload")
		case "step_changed":
			r.revisions[sid] = true
		case "process_changed":
			// The notification already includes the foreground process.
			// Keep only the desktop fields until the next refresh. Other
			// pending changes for this pane still require a full inspection.
			if r.foregrounds != nil && str(p, "creator_name") == terminal {
				r.foregrounds[bid] = readForegroundChange(obj(p, "payload"))
				r.signal()
				return
			}
		case "program_status_changed", "program_status_removed":
			if r.work != nil && str(p, "creator_name") == terminal {
				r.trackWork(bid, obj(p, "payload"))
			}
		case "title_changed", "pwd_changed":
			// These fields come from the block itself. Re-reading the
			// window tree first would stall a foreground handoff for an
			// extra round trip. Layout events still invalidate that tree.
		default:
			return
		}
		r.metadata[bid] = true
	default:
		return
	}
	r.signal()
}
func (r *publicClient) attach(sid string) (M, error) {
	if sid == "" {
		return nil, fmt.Errorf("no session selected")
	}
	if r.attached[sid] {
		return r.views[sid], nil
	}
	v, e := r.call("session.attach", M{"session_id": sid})
	if e != nil {
		return nil, e
	}
	view := obj(v, "view")
	if str(view, "session_id") != sid {
		return nil, fmt.Errorf("inconsistent session attachment")
	}
	r.attached[sid] = true
	r.views[sid] = view
	return view, nil
}

type targetError struct {
	kind, query, status, reason string
	candidates                  []M
}

func (e *targetError) Error() string { return fmt.Sprintf("%s %q: %s", e.kind, e.query, e.status) }
func (r *publicClient) target(q, kind, sid, wid string) (M, error) {
	return r.targetWithContext(q, kind, sid, wid, nil)
}
func (r *publicClient) targetWithContext(q, kind, sid, wid string, ctx M) (M, error) {
	scope := M{}
	if sid != "" {
		scope["session"] = sid
	}
	if wid != "" {
		scope["window"] = wid
	}
	p := M{"queries": []string{q}, "kinds": strings.Split(kind, ",")}
	if ctx != nil {
		p["context"] = ctx
	}
	if len(scope) > 0 && kind != "session" {
		p["scope"] = scope
	}
	v, e := r.call("target.resolve", p)
	if e != nil {
		return nil, e
	}
	for _, item := range list(v, "results") {
		row, _ := item.(M)
		if str(row, "status") == "resolved" {
			return obj(row, "target"), nil
		}
		return nil, &targetError{kind, q, str(row, "status"), str(row, "reason"), asMaps(row, "candidates")}
	}
	return nil, fmt.Errorf("no matching %s", kind)
}
func (r *publicClient) waitExit(bid string, limit time.Duration) (M, error) {
	var timeout <-chan time.Time
	if limit > 0 {
		timer := time.NewTimer(limit)
		defer timer.Stop()
		timeout = timer.C
	}
	for {
		r.mu.Lock()
		exit := r.exits[bid]
		r.mu.Unlock()
		if exit != nil {
			return exit, nil
		}
		select {
		case <-timeout:
			return nil, fmt.Errorf("timeout")
		case <-r.changed:
		case <-r.closed:
			return nil, io.EOF
		}
	}
}

func asMaps(o M, k string) []M {
	rows := list(o, k)
	result := make([]M, 0, len(rows))
	for _, item := range rows {
		if row, ok := item.(M); ok {
			result = append(result, row)
		}
	}
	return result
}
func findRow(o M, k, key, id string) M {
	for _, row := range asMaps(o, k) {
		if str(row, key) == id {
			return row
		}
	}
	return nil
}
func (r *publicClient) terminal(sid, bid, name string, args M) (M, error) {
	return r.call("block.method", M{"session_id": sid, "block_id": bid, "method": name, "args": args})
}
