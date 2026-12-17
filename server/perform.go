package main

import (
	"fmt"
	"time"
)

// A connection owns one FIFO. The timeout belongs to an active call only.
// All fields except the completed result are protected by Server.Mutex.
type performance struct {
	id      string
	payload M
	timeout time.Duration
	timer   *time.Timer
	done    chan struct{}
	result  M
	err     *requestError
}

func (q *performance) wait() (any, error) {
	<-q.done
	if q.err != nil {
		return nil, q.err
	}
	return q.result, nil
}

const remoteControlDisabled = "To allow actions from other clients, turn on Remote Control in Saurus Settings → General."

func (d *Server) beginPerform(caller *Peer, a M) *performance {
	d.Lock()
	defer d.Unlock()
	q := &performance{done: make(chan struct{})}
	fail := func(code, message string, status int) *performance {
		q.err = &requestError{code, message, status}
		close(q.done)
		return q
	}
	if a["client_id"] == nil {
		return fail("bad_request", "client_id is required", 400)
	}
	id, err := canonicalTargetID("client.perform", "client", str(a, "client_id"))
	if err != nil {
		return fail("bad_request", err.Error(), 400)
	}
	for _, kind := range []string{"session", "block"} {
		key := kind + "_id"
		if a[key] == nil {
			continue
		}
		value, err := canonicalTargetID("client.perform", kind, str(a, key))
		if err != nil {
			return fail("bad_request", err.Error(), 400)
		}
		a[key] = value
	}
	name := str(a, "action")
	if name == "" {
		return fail("bad_request", "action is required", 400)
	}
	if len(name) > 256 {
		return fail("bad_request", fmt.Sprintf("action must be at most 256 bytes, but it is %d bytes", len(name)), 400)
	}
	if _, ok := a["args"].(M); a["args"] != nil && !ok {
		return fail("bad_request", "args must be a JSON object", 400)
	}
	ms := num(a, "timeout_ms", 0)
	if ms < 0 {
		return fail("bad_request", "timeout_ms must not be negative", 400)
	}
	if float64(int64(ms)) != ms {
		return fail("bad_request", "invalid timeout_ms", 400)
	}
	if _, ok := a["timeout_ms"].(float64); a["timeout_ms"] != nil && !ok {
		return fail("bad_request", "timeout_ms must be an integer", 400)
	}
	if ms == 0 {
		ms = 10000
	}
	q.timeout = time.Duration(min(ms, 30000)) * time.Millisecond
	target := d.peers[id]
	if target == nil {
		if old := d.lost[id]; old != nil {
			label := first(str(obj(old.summary, "info"), "label"), id)
			q.payload = M{"action": name, "requester": fields(caller.summary(), "client_id info principal")}
			d.endPerform(&Peer{ID: id}, q, nil, &requestError{"client_unavailable", fmt.Sprintf("%q is waiting to reconnect", label), 409})
			return q
		}
		return fail("not_found", "client "+id+" not found", 404)
	}
	q.payload = fields(a, "action args session_id block_id origin")
	if q.payload["args"] == nil {
		delete(q.payload, "args")
	}
	q.payload["requester"] = fields(caller.summary(), "client_id info principal")
	if target.disableControl && target != caller {
		d.endPerform(target, q, nil, &requestError{"refused", remoteControlDisabled, 403})
		return q
	}
	// Legacy private clients have no reply frame for a performed command.
	if target.gui && target.revision < revClientCalls {
		target.send(encoded(M{"type": "perform", "external": target != caller, "action": name, "args": a["args"]}))
		q.result = M{"performed_by": target.ID}
		close(q.done)
		return q
	}
	validator, offered := target.validators[name]
	if len(target.offered) > 0 && !offered {
		d.endPerform(target, q, nil, &requestError{"not_supported", fmt.Sprintf("%q does not offer %q", target.actionLabel(), name), 400})
		return q
	}
	if validator != nil {
		// Client-supplied schemas must not block other terminals. A reconnect
		// or keymap reload while unlocked invalidates this request.
		d.Unlock()
		err := validator.validate(obj(a, "args"))
		d.Lock()
		if d.peers[id] != target || target.validators[name] != validator {
			return fail("client_unavailable", "client or action changed during validation", 503)
		}
		if target.disableControl && target != caller {
			return fail("refused", remoteControlDisabled, 403)
		}
		if err != nil {
			return fail("bad_request", fmt.Sprintf("arguments for %q: %v", name, err), 400)
		}
	}
	if len(target.performing) >= 17 {
		d.endPerform(target, q, nil, &requestError{"client_unavailable", "client queue is full", 503})
		return q
	}
	target.performing = append(target.performing, q)
	if len(target.performing) == 1 {
		d.startNext(target)
	}
	return q
}
func (p *Peer) actionLabel() string {
	return first(p.Label, str(p.Info, "name"), p.ID)
}
func (d *Server) startNext(p *Peer) {
	if len(p.performing) == 0 {
		return
	}
	q := p.performing[0]
	q.id = p.nextCall()
	q.payload["call_id"] = q.id
	d.direct(p, "client_perform_requested", q.payload)
	q.timer = time.AfterFunc(q.timeout, func() {
		d.Lock()
		defer d.Unlock()
		if len(p.performing) > 0 && p.performing[0] == q {
			// A remote session may still be loading when a short caller
			// timeout elapses. Retire its pending selection before the next
			// action or state update can reach this desktop.
			if p.selectExpiry && str(q.payload, "action") == "session.select" {
				p.send(encoded(M{"type": "saurus.perform_expired", "call_id": q.id}))
			}
			d.completePerform(p, nil, &requestError{"timeout", fmt.Sprintf("%q did not answer within %v", p.actionLabel(), q.timeout), 504})
		}
	})
}
func (d *Server) completePerform(p *Peer, result any, failure *requestError) {
	q := p.performing[0]
	p.performing = p.performing[1:]
	d.endPerform(p, q, result, failure)
	d.startNext(p)
}
func (d *Server) endPerform(p *Peer, q *performance, result any, failure *requestError) {
	if q.timer != nil {
		q.timer.Stop()
	}
	event := M{"client_id": p.ID, "action": q.payload["action"], "requester": q.payload["requester"], "outcome": "performed"}
	q.err = failure
	if failure != nil {
		event["outcome"] = failure.code
		event["error"] = M{"code": failure.code, "message": failure.message}
	} else {
		q.result = M{"performed_by": p.ID}
		if result != nil {
			q.result["result"] = result
		}
	}
	d.event("client_performed", event)
	close(q.done)
}
func (d *Server) answerPerform(p *Peer, a M, fail M) (M, error) {
	var e *requestError
	if fail != nil {
		code, message := str(fail, "code"), str(fail, "message")
		if code == "" || message == "" {
			return nil, badRequest("client errors need code and message")
		}
		// A client may supply a more specific error (e.g. invalid_value).
		// Keep that code for callers and subscribers even without a status mapping.
		status := 500
		switch code {
		case "refused":
			status = 403
		case "bad_request", "not_supported":
			status = 400
		case "not_found":
			status = 404
		case "client_unavailable", "conflict":
			status = 409
		case "too_large":
			status = 413
		case "timeout":
			status = 504
		}
		e = &requestError{code, message, status}
	}
	d.completePerform(p, a["result"], e)
	return M{}, nil
}

func (d *Server) inspectClient(id string) (M, error) {
	p := d.peers[id]
	if p == nil {
		if old := d.lost[id]; old != nil {
			return M{"client": old.summary}, nil
		}
		return nil, &requestError{"not_found", "client " + id + " not found", 404}
	}
	v := M{"client": p.summary()}
	if len(p.offered) > 0 {
		v["actions"] = p.offered
	}
	return v, nil
}
