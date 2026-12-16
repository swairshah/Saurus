package main

import "sync"

// A Lua callback may be waiting for a process or for an RPC on the same
// connection that delivers events. Never block the control reader on Lua.
// Limit both tiny-event bursts and large payloads, per script.
const (
	maxLuaEvents     = 32768
	maxLuaEventBytes = 16 << 20
)

type luaEvents struct {
	mu      sync.Mutex
	queue   [][]byte
	bytes   int
	skipped int
	dropped int
	wake    chan struct{}
}

func (q *luaEvents) publish(message []byte) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.queue) >= maxLuaEvents || len(message) > maxLuaEventBytes-q.bytes {
		q.dropped++
	} else {
		q.queue = append(q.queue, message)
		q.bytes += len(message)
	}
	if q.wake != nil {
		close(q.wake)
		q.wake = nil
	}
}

var luaEventReady = func() <-chan struct{} {
	ch := make(chan struct{})
	close(ch)
	return ch
}()

// There is one VM reader. During a CLI rex.wait, advance a separate
// position through the very same messages. Handlers will still receive
// them in order when the current callback returns, even on a timeout.
func (q *luaEvents) ready(wait bool) <-chan struct{} {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.dropped > 0 || len(q.queue) > 0 && (!wait || q.skipped < len(q.queue)) {
		return luaEventReady
	}
	if q.wake == nil {
		q.wake = make(chan struct{})
	}
	return q.wake
}

func (q *luaEvents) take(wait bool) ([]byte, int) {
	q.mu.Lock()
	defer q.mu.Unlock()
	dropped := q.dropped
	q.dropped = 0
	if len(q.queue) == 0 || wait && q.skipped == len(q.queue) {
		return nil, dropped
	}
	if wait {
		message := q.queue[q.skipped]
		q.skipped++
		return message, dropped
	}
	message := q.queue[0]
	q.queue[0] = nil
	q.queue = q.queue[1:]
	q.bytes -= len(message)
	if q.skipped > 0 {
		q.skipped--
	}
	if len(q.queue) == 0 {
		q.queue = nil
	}
	return message, dropped
}
