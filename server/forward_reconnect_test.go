package main

import (
	"io"
	"net"
	"testing"
	"testing/synctest"
)

// One inbound connection, then the listener shuts down.
type singleForwardListener struct {
	net.Listener
	next net.Conn
}

func (l *singleForwardListener) Accept() (net.Conn, error) {
	c := l.next
	if c == nil {
		return nil, net.ErrClosed
	}
	l.next = nil
	return c, nil
}

func TestForwardAttemptIsolation(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		g := &forwardGroup{}
		accept := func() net.Conn {
			client, incoming := net.Pipe()
			go g.accept(t.Context(), "block:test", &singleForwardListener{next: incoming})
			synctest.Wait()
			return client
		}
		g.beginAttempt()
		stale := accept()
		defer stale.Close()
		g.queued = []forwardRequest{{block: "block:test", ref: "conn:stale"}}
		g.endAttempt()

		g.beginAttempt()
		defer g.endAttempt()
		synctest.Wait()
		if _, err := stale.Read(make([]byte, 1)); err != io.EOF || len(g.queued) != 0 {
			t.Fatal("a failed handshake retained a local socket or reverse request")
		}
		fresh := accept()
		defer fresh.Close()
		r := <-g.attempt.Load().incoming
		defer r.conn.Close()
		go fresh.Write([]byte("X"))
		buf := make([]byte, 1)
		if _, err := io.ReadFull(r.conn, buf); err != nil || buf[0] != 'X' || r.block != "block:test" {
			t.Fatal("early local connection did not reach the correct attempt")
		}
	})
}
