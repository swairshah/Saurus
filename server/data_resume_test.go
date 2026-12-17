package main

import (
	"bytes"
	"encoding/binary"
	"testing"
	"time"
)

func TestDisplayResume(t *testing.T) {
	f := setup(t)
	bid := f.create()
	sid := str(f.call("session.view", M{}), "session_id")
	f.call("session.attach", M{"session_id": sid})
	d := f.d
	d.Lock()
	defer d.Unlock()
	now := time.Now()
	b := d.blocks[bid]
	b.channels = make(map[*dataChannel]bool)
	target := &terminalTicket{clientID: f.p.ID, principal: "local", blockID: bid, sessionID: sid, dataReference: dataReference{"terminal", dataProtocol}}
	display := ticket{block: b, terminal: target}
	pause := func() []byte {
		welcome, key := dataWelcome(127)
		ch := &dataChannel{clientID: f.p.ID, nonce: 127, out: make(chan []byte, 2)}
		ch.push([]byte("queued"))
		d.pauseDisplay(display, ch, key, 19, now)
		hello := make([]byte, 25)
		hello[0] = 2
		copy(hello[1:], welcome[1:17])
		binary.LittleEndian.PutUint64(hello[17:], 19)
		return hello
	}
	claim := func(hello []byte, principal, protocol string, reason byte) *pausedDisplay {
		t.Helper()
		ticket, p, got := d.resumeDisplay(hello, principal, protocol, now)
		if got != reason || reason == 0 && (ticket.block != b || p == nil) || reason != 0 && p != nil {
			t.Fatalf("resume result %d, expected %d", got, reason)
		}
		return p
	}
	empty := func() {
		t.Helper()
		if len(d.pausedDisplays) != 0 || len(b.channels) != 0 {
			t.Fatalf("retained %d resume records and %d data channels", len(d.pausedDisplays), len(b.channels))
		}
	}
	hello := pause()
	b.stream([]byte(" missed"))
	claim(hello, "other", dataProtocol, 1)
	p := claim(hello, "local", dataProtocol, 0)
	if !bytes.Equal(p.backlog, []byte("queued missed")) || p.stream.nonce != 127 {
		t.Fatal("resume lost bytes or changed metadata markers")
	}
	claim(hello, "local", dataProtocol, 1)
	empty()

	claim(pause(), "local", byteProtocol, 7)
	for offset, reason := range map[byte]byte{18: 3, 20: 5} {
		h := pause()
		h[17] = offset
		claim(h, "local", dataProtocol, reason)
		empty()
	}
	hello = pause()
	d.expireStreams(now.Add(reconnectWindow - time.Millisecond))
	if len(d.pausedDisplays) != 1 {
		t.Fatal("expired early")
	}
	d.expireStreams(now.Add(reconnectWindow))
	claim(hello, "local", dataProtocol, 1)
	empty()

	hello = pause()
	b.stream(make([]byte, maxPausedBytes))
	claim(hello, "local", dataProtocol, 1)
	empty()
	hello = pause()
	b.finishStreams(f.p.ID)
	claim(hello, "local", dataProtocol, 1)
	empty()
	hello = pause()
	d.tickets = map[string]ticket{"fresh": {terminal: target, expires: time.Now().Add(time.Minute)}}
	if _, reason := d.takeTicket("fresh", "local", dataProtocol); reason != 0 {
		t.Fatalf("fresh snapshot rejected with %d", reason)
	}
	claim(hello, "local", dataProtocol, 1)
	empty()
}

func TestFinishedByteStream(t *testing.T) {
	d := &Server{}
	welcome, key := dataWelcome(0)
	hello := append([]byte{2}, welcome[1:25]...)
	claim := func(principal string, now time.Time, want byte) {
		t.Helper()
		if _, paused, reason := d.resumeDisplay(hello, principal, byteProtocol, now); paused != nil || reason != want {
			t.Fatalf("finished byte stream returned reason %d, want %d", reason, want)
		}
	}
	claim("sender", time.Now(), 1)
	d.finishByteStream(key, "sender")
	until := d.finishedBytes[0].until
	claim("unrelated", time.Now(), 1)
	claim("sender", until.Add(-time.Millisecond), 3)
	claim("sender", until, 1)
	d.expireStreams(until)
	if len(d.finishedBytes) != 0 {
		t.Fatal("retained expired byte stream")
	}
	d.finishByteStream(key, "sender")
	for range maxFinishedByteStreams {
		d.finishByteStream([32]byte{}, "other")
	}
	claim("sender", time.Now(), 1)
	if len(d.finishedBytes) != maxFinishedByteStreams {
		t.Fatal("finished byte stream history exceeded its limit")
	}
}
