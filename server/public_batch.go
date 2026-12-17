package main

import (
	"fmt"
	"strconv"
	"time"
)

// Terminal inspection reads process, title and status independently for
// each pane. Fit 32 panes in one round trip without increasing the number
// of simultaneous state changes or unacknowledged keyboard events.
const maxControlBatch = 32
const maxInspectionBatch = 3 * maxControlBatch

type controlQuery struct {
	method string
	params M
	result M
	err    error
}
type controlBatch []*controlQuery

func (batch *controlBatch) add(method string, params M) *controlQuery {
	q := &controlQuery{method: method, params: params}
	*batch = append(*batch, q)
	return q
}

func (q *controlQuery) receive(reply M) {
	if err := obj(reply, "error"); len(err) > 0 {
		q.err = &requestError{first(str(err, "code"), "request_failed"), q.method + ": " + first(str(err, "message"), str(err, "code"), "request failed"), int(num(err, "status", 500))}
		return
	}
	q.result = obj(reply, "payload")
}

// Desktop input and client replies may be sent while a refresh is in
// progress. Their acknowledgements stay separate from batch results.
func (r *publicClient) sendControl(prefix, method string, params M) (string, error) {
	return r.sendRequest(prefix, method, params, nil)
}

func (r *publicClient) sendRequest(prefix, method string, params M, reply chan M) (string, error) {
	if r.apiRevision > 0 && r.apiRevision < 33 {
		var err error
		if params, err = legacyCloseParams(method, params); err != nil {
			return "", err
		}
	}
	r.writeMu.Lock()
	defer r.writeMu.Unlock()
	r.seq++
	id := prefix + strconv.Itoa(r.seq)
	if reply != nil {
		r.asyncReplies.Store(id, reply)
	}
	r.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	return id, r.conn.WriteJSON(M{"type": "request", "id": id, "method": method, "payload": params})
}

func (r *publicClient) exchange(batch controlBatch, timeout time.Duration) error {
	return r.exchangeBounded(batch, timeout, maxControlBatch)
}

func (r *publicClient) exchangeBounded(batch controlBatch, timeout time.Duration, limit int) error {
	for len(batch) > 0 {
		count := min(len(batch), limit)
		pending, err := r.sendBatch(batch[:count])
		if err != nil {
			return err
		}
		if err = r.receiveBatch(pending, timeout); err != nil {
			return err
		}
		batch = batch[count:]
	}
	return nil
}

type pendingBatch struct {
	method  string
	replies map[string]*controlQuery
}

// Write the whole batch before later keyboard events. A newly mounted
// terminal can then relay input while its resize acknowledgements arrive.
func (r *publicClient) sendBatch(batch controlBatch) (*pendingBatch, error) {
	pending := &pendingBatch{batch[0].method, make(map[string]*controlQuery, len(batch))}
	for _, q := range batch {
		id, err := r.sendControl("", q.method, q.params)
		if err != nil {
			return nil, err
		}
		pending.replies[id] = q
	}
	return pending, nil
}

func (r *publicClient) receiveBatch(pending *pendingBatch, timeout time.Duration) error {
	return r.receiveFrom(r.responses, pending, timeout)
}

func (r *publicClient) receiveFrom(replies <-chan M, pending *pendingBatch, timeout time.Duration) error {
	deadline := time.After(timeout)
	for len(pending.replies) > 0 {
		select {
		case reply := <-replies:
			id := str(reply, "id")
			q := pending.replies[id]
			if q == nil {
				return fmt.Errorf("unexpected control response %q", id)
			}
			delete(pending.replies, id)
			q.receive(reply)
		case <-r.closed:
			return r.readError
		case <-deadline:
			r.conn.Close()
			return fmt.Errorf("%s timed out", pending.method)
		}
	}
	return nil
}

func (r *publicClient) call(method string, p M) (M, error) {
	timeout := 12 * time.Second
	if method == "client.action" || method == "client.perform" {
		timeout = time.Hour + 32*time.Second
	}
	q := &controlQuery{method: method, params: p}
	if err := r.exchange(controlBatch{q}, timeout); err != nil {
		return nil, err
	}
	return q.result, q.err
}
