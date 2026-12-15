package main

// Client for servers that speak the public Rex API and do not implement our
// local UI extensions. Only the control actor sends RPCs. The reader keeps
// receiving events while a request is in flight (including a rapid PTY exit).
import (
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"strconv"
	"strings"
	"sync"
	"time"
)

type publicClient struct {
	conn      *websocket.Conn
	endpoint  string
	responses chan M
	desktop   chan M
	closed    chan struct{}
	changed   chan struct{}
	seq       int
	readError error
	active    string
	attached  map[string]bool
	views     map[string]M
	// Events are coalesced by session, not discarded during reconciliation.
	mu          sync.Mutex
	revisions   map[string]bool
	refreshList bool
	metadata    map[string]bool
	exits       map[string]M
	exitOrder   []string
	script      *Runtime
}

func publicConnection(c *websocket.Conn, host string) *publicClient {
	r := &publicClient{conn: c, endpoint: host, closed: make(chan struct{}), responses: make(chan M, 1), desktop: make(chan M, 128), changed: make(chan struct{}, 1), attached: map[string]bool{}, views: map[string]M{}, revisions: map[string]bool{}, metadata: map[string]bool{}, exits: map[string]M{}}
	c.SetReadLimit(16 << 20)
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
	switch name {
	case "session_created", "session_destroyed", "session_moved", "session_label_changed", "session_state_changed":
		r.refreshList = true
	case "window_created", "window_closed", "window_label_changed", "block_created", "block_closed", "block_label_changed", "active_window_changed", "session_view_changed":
		if sid != "" {
			r.revisions[sid] = true
		}
	case "block_event":
		switch str(p, "name") {
		case "child_exited":
			if _, ok := r.exits[bid]; !ok {
				r.exitOrder = append(r.exitOrder, bid)
			}
			if len(r.exitOrder) > 512 {
				delete(r.exits, r.exitOrder[0])
				r.exitOrder = r.exitOrder[1:]
			}
			r.exits[bid] = obj(p, "payload")
		case "title_changed", "pwd_changed", "process_changed", "program_status_changed", "program_status_removed", "step_changed":
		default:
			return
		}
		r.metadata[bid] = true
		r.revisions[sid] = true
	default:
		return
	}
	r.signal()
}
func (r *publicClient) call(method string, p M) (M, error) {
	r.seq++
	id := strconv.Itoa(r.seq)
	r.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if err := r.conn.WriteJSON(M{"type": "request", "id": id, "method": method, "payload": p}); err != nil {
		return nil, err
	}
	timeout := 12 * time.Second
	if method == "client.action" || method == "client.perform" {
		timeout = time.Hour + 32*time.Second
	}
	select {
	case reply := <-r.responses:
		if str(reply, "id") != id {
			return nil, fmt.Errorf("out of order reply to %s", method)
		}
		if err := obj(reply, "error"); len(err) > 0 {
			return nil, &requestError{first(str(err, "code"), "request_failed"), method + ": " + first(str(err, "message"), str(err, "code"), "request failed"), int(num(err, "status", 500))}
		}
		return obj(reply, "payload"), nil
	case <-r.closed:
		return nil, r.readError
	case <-time.After(timeout):
		r.conn.Close()
		return nil, fmt.Errorf("%s timed out", method)
	}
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

type targetError struct{ kind, query, status string }

func (e *targetError) Error() string { return fmt.Sprintf("%s %q: %s", e.kind, e.query, e.status) }
func (r *publicClient) target(q, kind, sid, wid string) (M, error) {
	scope := M{}
	if sid != "" {
		scope["session"] = sid
	}
	if wid != "" {
		scope["window"] = wid
	}
	p := M{"queries": []string{q}, "kinds": strings.Split(kind, ",")}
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
		return nil, &targetError{kind, q, str(row, "status")}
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
