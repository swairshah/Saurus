package main

import (
	"encoding/base64"
	"strings"
	"testing"
	"time"
)

func TestTerminalTicketScope(t *testing.T) {
	f := setup(t)
	bid := f.create()
	sid := str(f.call("session.view", M{}), "session_id")
	f.p.revision = 41
	args := M{"block_id": bid, "session_id": sid, "data_ref_id": "terminal", "subprotocol": dataProtocol}
	if _, err := f.d.call(f.p, "data.connect", args); err == nil {
		t.Fatal("issued a display ticket before attach")
	}
	f.call("session.attach", M{"session_id": sid})
	key := func() string {
		t.Helper()
		raw, err := base64.RawURLEncoding.DecodeString(str(f.call("data.connect", args), "ticket"))
		if err != nil || len(raw) != 16 {
			t.Fatalf("invalid ticket: %v", err)
		}
		return string(raw)
	}
	first, second, third, fourth := key(), key(), key(), key()
	d := f.d
	d.Lock()
	defer d.Unlock()
	claim := func(k, principal string, reason byte) {
		t.Helper()
		ticket, got := d.takeTicket(k, principal, dataProtocol)
		if got != reason || reason == 0 && ticket.block != d.blocks[bid] {
			t.Fatalf("ticket result %d, want %d", got, reason)
		}
	}
	// A different principal can't consume another client's valid ticket.
	claim(first, "other", 1)
	claim(first, "local", 0)
	claim(first, "local", 1)
	stale := d.tickets[second]
	stale.expires = time.Now().Add(-time.Second)
	d.tickets[second] = stale
	claim(second, "local", 1)
	// A control interruption alone must not invalidate a display that
	// was already being opened. Expiry ends that privilege.
	now := time.Now()
	d.disconnect(f.p, true, now)
	claim(third, "local", 0)
	d.expireClients(now.Add(reconnectWindow))
	claim(fourth, "local", 1)
	if len(d.tickets) != 0 {
		t.Fatal("leaked display tickets")
	}
}

func TestTerminalReferenceLimits(t *testing.T) {
	for _, tc := range []struct {
		ref, protocol string
		valid         bool
	}{
		{"terminal", "", true},
		{strings.Repeat("界", 85) + "a", strings.Repeat("a", 128), true},
		{"", "", false},
		{strings.Repeat("界", 86), "", false},
		{"terminal", strings.Repeat("a", 129), false},
		{"terminal", "bad name", false},
		{"terminal", "bad:name", false},
	} {
		if _, err := parseDataReference(M{"data_ref_id": tc.ref, "subprotocol": tc.protocol}); (err == nil) != tc.valid {
			t.Fatalf("%q, %q: %v", tc.ref, tc.protocol, err)
		}
	}
}
