package main

import (
	"context"
	"fmt"
	"log"
	"math"
	"slices"
	"strconv"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

type requestError struct {
	code, message string
	status        int
}

func (e *requestError) Error() string { return e.message }
func badRequest(msg string) error     { return &requestError{"bad_request", msg, 400} }
func unknownCall(key string) error {
	return &requestError{"not_found", fmt.Sprintf("no call %q is waiting for a reply: it was never made, was already answered, or timed out", key), 404}
}

type question struct {
	options M
	timeout time.Duration
	ids     []string
}
type promptResult struct {
	value          any
	reason, detail string
}
type prompt struct {
	question
	recipients map[*Peer]string
	done       chan struct{}
	result     promptResult
}

func parseQuestion(kind string, opts M) (question, error) {
	q := question{options: M{"kind": kind}, timeout: 300 * time.Second}
	if str(opts, "title") == "" {
		return q, fmt.Errorf("a title is required")
	}
	for _, key := range []string{"title", "value", "placeholder", "confirm"} {
		if v, ok := opts[key]; ok {
			if _, good := v.(string); !good {
				return q, fmt.Errorf("%s must be text", key)
			}
			q.options[key] = v
		}
	}
	if v, ok := opts["timeout"]; ok {
		seconds, good := v.(float64)
		if !good || seconds <= 0 {
			return q, fmt.Errorf("timeout must be a positive number")
		}
		q.timeout = time.Duration(math.Max(1, math.Min(3600000, math.Round(seconds*1000)))) * time.Millisecond
	}
	if kind == "input" {
		return q, nil
	}
	if kind != "pick" {
		return q, fmt.Errorf("unknown prompt kind")
	}
	for _, key := range []string{"multiple", "allow_other"} {
		if v, ok := opts[key]; ok {
			b, good := v.(bool)
			if !good {
				return q, fmt.Errorf("%s must be a boolean", key)
			}
			if b {
				q.options[key] = true
			}
		}
	}
	many := flag(opts, "multiple", false)
	if many && flag(opts, "allow_other", false) {
		return q, fmt.Errorf("multiple and allow_other cannot be combined")
	}
	items, ok := opts["items"].([]any)
	if empty, isTable := opts["items"].(M); isTable && len(empty) == 0 {
		ok = true
	}
	if !ok || len(items) > 2000 {
		return q, fmt.Errorf("items must be a list of at most 2000 choices")
	}
	seen := map[string]bool{}
	rows := []M{}
	for i, raw := range items {
		item, _ := raw.(M)
		if text, isText := raw.(string); isText {
			item = M{"id": text}
		}
		key := str(item, "id")
		if key == "" || seen[key] {
			return q, fmt.Errorf("items[%d] must have a unique nonempty id", i+1)
		}
		seen[key] = true
		q.ids = append(q.ids, key)
		row := M{"id": key, "title": key}
		for _, k := range []string{"title", "subtitle", "icon", "detail"} {
			if v, ok := item[k]; ok {
				value, valid := v.(string)
				if !valid {
					return q, fmt.Errorf("items[%d].%s must be text", i+1, k)
				}
				if k == "icon" && !slices.Contains(strings.Fields("document folder branch terminal code server database package globe link person tag clock star gear plus"), value) {
					log.Printf("rex.ui.pick: ignoring unknown icon %q", value)
					continue
				}
				row[k] = value
			}
		}
		if v, ok := item["selected"]; ok {
			selected, good := v.(bool)
			if !good || selected && !many {
				return q, fmt.Errorf("selected must be a boolean in a multiple selection")
			}
			if selected {
				row["selected"] = true
			}
		}
		rows = append(rows, row)
	}
	q.options["items"] = rows
	return q, nil
}

func (q question) decode(answer M) (promptResult, error) {
	invalid := func(reason string) (promptResult, error) { return promptResult{}, badRequest(reason) }
	if len(answer) != 1 {
		return invalid("expected one prompt answer")
	}
	if flag(answer, "cancelled", false) {
		return promptResult{reason: "cancelled"}, nil
	}
	if value, ok := answer["text"].(string); ok {
		if str(q.options, "kind") == "input" {
			return promptResult{value: value}, nil
		}
		if flag(q.options, "allow_other", false) {
			return promptResult{value: M{"text": value}}, nil
		}
	}
	values, ok := answer["ids"].([]any)
	multiple := flag(q.options, "multiple", false)
	if !ok || str(q.options, "kind") != "pick" || (!multiple && len(values) != 1) {
		return invalid("expected a selection from the offered choices")
	}
	chosen := map[string]bool{}
	for _, v := range values {
		id, valid := v.(string)
		if !valid || chosen[id] {
			return invalid("invalid or repeated selection")
		}
		chosen[id] = true
	}
	ordered := []string{}
	for _, k := range q.ids {
		if chosen[k] {
			ordered = append(ordered, k)
		}
	}
	if len(ordered) != len(values) {
		return invalid("unknown selection")
	}
	if multiple {
		return promptResult{value: ordered}, nil
	}
	return promptResult{value: ordered[0]}, nil
}

func (p *Peer) nextCall() string { p.serial++; return strconv.FormatUint(p.serial, 10) }
func (d *Server) direct(p *Peer, name string, payload M) {
	d.seq++
	p.send(encoded(M{"type": "event", "payload": M{"type": name, "payload": payload}, "seq": d.seq}))
}

// Prompt IDs are connection-local. All recipient changes and winner selection
// take place under the server lock, including disconnects and expiry.
func (d *Server) ask(action string, q question, caller *Peer) *prompt {
	d.Lock()
	defer d.Unlock()
	item := &prompt{question: q, recipients: map[*Peer]string{}, done: make(chan struct{})}
	fallback := "no_client"
	for _, p := range d.peers {
		if !p.gui && str(p.Info, "kind") != "app" || (p.disableControl && p != caller) {
			continue
		}
		if !p.gui && p.revision < revClientCalls {
			if fallback == "no_client" {
				fallback = "unsupported"
			}
			continue
		}
		if p.question != nil {
			fallback = "busy"
			continue
		}
		key := p.nextCall()
		p.question = item
		item.recipients[p] = key
		if p.gui && p.revision < revClientCalls {
			opts := M{}
			for k, v := range q.options {
				opts[k] = v
			}
			opts["timeout"] = q.timeout.Seconds()
			p.send(encoded(M{"type": "prompt", "kind": str(q.options, "kind"), "options": opts, "request_id": key}))
		} else {
			d.direct(p, "client_prompt_requested", M{"action": action, "call_id": key, "prompt": q.options, "timeout_ms": q.timeout.Milliseconds()})
		}
	}
	if len(item.recipients) == 0 {
		d.finishPrompt(item, nil, promptResult{reason: fallback})
	}
	return item
}
func (d *Server) finishPrompt(q *prompt, winner *Peer, result promptResult) {
	select {
	case <-q.done:
		return
	default:
	}
	q.result = result
	reason := "answered"
	if result.reason != "" && winner == nil {
		reason = "cancelled"
	}
	if result.reason == "timeout" {
		reason = "timeout"
	}
	for p, key := range q.recipients {
		p.question = nil
		if p != winner {
			d.direct(p, "client_prompt_ended", M{"call_id": key, "reason": reason})
		}
	}
	close(q.done)
}
func (d *Server) dropPrompt(p *Peer, result promptResult) {
	q := p.question
	if q == nil {
		return
	}
	delete(q.recipients, p)
	p.question = nil
	if len(q.recipients) == 0 {
		d.finishPrompt(q, nil, result)
	}
}
func (d *Server) reply(p *Peer, a M) (M, error) {
	key := str(a, "call_id")
	if key == "" && p.gui && str(a, "request_id") != "" {
		key = str(a, "request_id")
		switch v := a["value"].(type) {
		case string:
			if p.question != nil && str(p.question.options, "kind") == "pick" {
				a["result"] = M{"ids": []any{v}}
			} else {
				a["result"] = M{"text": v}
			}
		case []any:
			a["result"] = M{"ids": v}
		case M:
			a["result"] = v
		default:
			if code := str(a, "error"); code != "" {
				a["error"] = M{"code": code, "message": code}
			} else {
				a["result"] = M{"cancelled": true}
			}
		}
	}
	_, result := a["result"]
	fail, failed := a["error"].(M)
	if key == "" {
		return nil, badRequest("client reply request: call_id is required")
	}
	if result == failed || a["error"] != nil && !failed {
		return nil, badRequest(fmt.Sprintf("the reply to call %q must set exactly one of result and error", key))
	}
	if p.routes[key] != nil {
		return replyRoute(p, key, a["result"], fail)
	}
	if len(p.performing) > 0 && p.performing[0].id == key {
		return d.answerPerform(p, a, fail)
	}
	q := p.question
	if q == nil || q.recipients[p] != key {
		return nil, unknownCall(key)
	}
	if failed {
		why := promptResult{reason: "failed", detail: "the client could not show the prompt: " + str(fail, "message")}
		if str(fail, "code") == "not_supported" {
			why = promptResult{reason: "unsupported"}
		}
		d.dropPrompt(p, why)
		return M{}, nil
	}
	value, e := q.decode(obj(a, "result"))
	if e != nil {
		return nil, e
	}
	d.finishPrompt(q, p, value)
	return M{}, nil
}

type actionFrame struct {
	routes  actionRoutes
	release func()
	name    string
	caller  *Peer
	timer   *time.Timer
	cancel  context.CancelFunc
	started time.Time
	left    time.Duration
}

// Give each running action its own Lua stack. Only one stack executes Lua at
// any time. A suspended prompt keeps its locals and shares configuration state.
func (r *Runtime) beginAction(name string, caller *Peer) func() {
	thread, cancel := r.root.NewThread()
	frame := &actionFrame{name: name, caller: caller, left: 30 * time.Second, started: time.Now(), cancel: cancel}
	if strings.HasPrefix(name, "__key_") {
		frame.left = 5 * time.Second
	}
	frame.timer = time.AfterFunc(frame.left, cancel)
	r.L, r.frame = thread, frame
	return func() {
		frame.timer.Stop()
		cancel()
		r.L = r.root
		r.L.G.CurrentThread = r.L
		r.frame = nil
	}
}

// Only the dedicated action and event stacks can hand the VM back. The
// root stack also runs configuration loading and standalone CLI scripts.
func (r *Runtime) canPark(L *lua.LState) bool {
	return L == r.L && L != r.root && (r.work == nil || r.work.caller != r.root)
}

func (r *Runtime) park(L *lua.LState) func() {
	frame, peer, work := r.frame, r.peer, r.work
	L.CallByParam(lua.P{Fn: r.api.RawGetString("_save_context"), NRet: 1})
	restore := L.Get(-1)
	L.Pop(1)
	if frame != nil {
		frame.timer.Stop()
		frame.left -= time.Since(frame.started)
	}
	r.L, r.frame, r.peer, r.work = r.root, nil, nil, nil
	r.root.G.CurrentThread = r.root
	r.Unlock()
	return func() {
		r.Lock()
		r.L, r.frame, r.peer, r.work = L, frame, peer, work
		L.G.CurrentThread = L
		if frame != nil {
			frame.started = time.Now()
			frame.timer.Reset(frame.left)
		}
		L.CallByParam(lua.P{Fn: restore, NRet: 0})
	}
}
func (r *Runtime) promptLua(L *lua.LState) int {
	kind := L.CheckString(1)
	q, e := parseQuestion(kind, table(L, 2))
	if e != nil {
		L.RaiseError("rex.ui.%s: %s", kind, e)
	}
	frame := r.frame
	denied := frame == nil || strings.HasPrefix(frame.name, "__key_") || r.L != L ||
		r.work != nil && r.work.caller != nil
	if !denied {
		for n := 1; n < 256; n++ {
			at, ok := L.GetStack(n)
			if !ok {
				break
			}
			f, _ := L.GetInfo("f", at, lua.LNil)
			if fn, ok := f.(*lua.LFunction); ok && fn.IsG {
				denied = true
				break
			}
		}
	}
	if denied {
		if r.scriptMode {
			return push(L, nil, fmt.Errorf("unsupported"))
		}
		L.Push(lua.LNil)
		L.Push(lua.LString("failed"))
		L.Push(lua.LString("prompts require the body of a named action"))
		return 3
	}
	d := r.d
	item := d.ask(frame.name, q, frame.caller)
	resume := r.park(L)
	if frame.release != nil {
		frame.release()
	}
	wait := time.NewTimer(q.timeout)
	result := promptResult{reason: "cancelled"}
	select {
	case <-item.done:
	case <-wait.C:
		result.reason = "timeout"
	case <-r.stop:
	case <-frame.caller.done:
	case <-d.stop:
	}
	wait.Stop()
	d.Lock()
	d.finishPrompt(item, nil, result)
	result = item.result
	d.Unlock()
	resume()
	select {
	case <-r.stop:
		L.RaiseError("configuration reloaded during action")
	default:
	}
	if result.reason == "" {
		return push(L, result.value, nil)
	}
	L.Push(lua.LNil)
	L.Push(lua.LString(result.reason))
	if result.detail != "" {
		L.Push(lua.LString(result.detail))
		return 3
	}
	return 2
}
