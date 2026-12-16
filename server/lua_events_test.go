package main

import (
	"fmt"
	"testing"
	"time"
)

func TestLuaEventWaitRetainsOrderedCallbacks(t *testing.T) {
	var q luaEvents
	expectIdle := func(wait bool) {
		t.Helper()
		select {
		case <-q.ready(wait):
			t.Fatal("reader was woken without an unread event")
		default:
		}
	}
	read := func(wait bool, expected string) {
		t.Helper()
		select {
		case <-q.ready(wait):
		case <-time.After(time.Second):
			t.Fatal("reader was not woken")
		}
		got, lost := q.take(wait)
		if lost != 0 || string(got) != expected {
			t.Fatalf("got %q (lost %d), expected %q", got, lost, expected)
		}
	}
	expectIdle(false)
	q.publish([]byte("first"))
	q.publish([]byte("second"))
	read(true, "first")
	read(true, "second")
	expectIdle(true)
	read(false, "first")
	expectIdle(true)
	q.publish([]byte("third"))
	read(true, "third")
	read(false, "second")
	read(false, "third")
	expectIdle(false)
	if q.queue != nil || q.bytes != 0 || q.skipped != 0 {
		t.Fatal("drained queue retained events")
	}
}

func TestLuaEventProducerNeverBlocksOnBusyHandler(t *testing.T) {
	var q luaEvents
	const count = 4096
	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := 0; i < count; i++ {
			q.publish([]byte(fmt.Sprint(i)))
		}
	}()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("control reader blocked waiting for callback")
	}
	for i := 0; i < count; i++ {
		raw, lost := q.take(false)
		if string(raw) != fmt.Sprint(i) || lost != 0 {
			t.Fatalf("event %d received %q, lost %d", i, raw, lost)
		}
	}
}

func TestLuaEventOverflowIsReportedOnceAndRecovers(t *testing.T) {
	var q luaEvents
	event := []byte("pending")
	for i := 0; i < maxLuaEvents+3; i++ {
		q.publish(event)
	}
	if msg, lost := q.take(false); string(msg) != "pending" || lost != 3 {
		t.Fatalf("count limit: %q %d", msg, lost)
	}
	if _, lost := q.take(false); lost != 0 {
		t.Fatal("reported the same overflow twice")
	}
	var large luaEvents
	chunk := make([]byte, maxLuaEventBytes/2)
	large.publish(chunk)
	large.publish(chunk)
	large.publish(event)
	if _, lost := large.take(false); lost != 1 {
		t.Fatalf("byte limit lost %d", lost)
	}
	large.publish(event)
	large.take(false)
	if msg, lost := large.take(false); string(msg) != "pending" || lost != 0 {
		t.Fatalf("no recovery: %q %d", msg, lost)
	}
}
