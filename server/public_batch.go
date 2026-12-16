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

// Only the desktop input path can write while a refresh is in progress.
// Its replies go to desktop, separate from batch results on responses.
func (r *publicClient) sendControl(prefix, method string, params M) (string, error) {
	r.writeMu.Lock()
	defer r.writeMu.Unlock()
	r.seq++
	id := prefix + strconv.Itoa(r.seq)
	r.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	return id, r.conn.WriteJSON(M{"type": "request", "id": id, "method": method, "payload": params})
}

func (r *publicClient) exchange(batch controlBatch, timeout time.Duration) error {
	return r.exchangeBounded(batch, timeout, maxControlBatch)
}

func (r *publicClient) exchangeBounded(batch controlBatch, timeout time.Duration, limit int) error {
	for len(batch) > 0 {
		count := min(len(batch), limit)
		pending := make(map[string]*controlQuery, count)
		for _, q := range batch[:count] {
			id, err := r.sendControl("", q.method, q.params)
			if err != nil {
				return err
			}
			pending[id] = q
		}
		deadline := time.After(timeout)
		for len(pending) > 0 {
			select {
			case reply := <-r.responses:
				id := str(reply, "id")
				q := pending[id]
				if q == nil {
					return fmt.Errorf("unexpected control response %q", id)
				}
				delete(pending, id)
				q.receive(reply)
			case <-r.closed:
				return r.readError
			case <-deadline:
				r.conn.Close()
				return fmt.Errorf("%s timed out", batch[0].method)
			}
		}
		batch = batch[count:]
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
