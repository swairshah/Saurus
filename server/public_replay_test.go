package main

import (
	"bytes"
	"testing"
)

func TestResizeReplayBoundaries(t *testing.T) {
	src := newScreen(80, 24)
	defer src.free()
	src.write([]byte("\x1b[1;32mremote$ vim\x1b[0m"))
	frame := src.render(3)
	if frame == nil {
		t.Skip("requires libghostty")
	}
	// The tty emits part of a color command, resizes, then sends its
	// remaining bytes. A marker can share a packet with either side.
	before := []byte("\x1b[?1049h\x1b[Htable\x1b[3;4H\x1b[48;2;21;")
	after := []byte("22;23m界\x1b[0m")
	src.write(before)
	src.resize(60, 20)
	expected := replaySnapshot(src.render(3), terminalSizeRequest{cols: 60, rows: 20})
	src.write(after)
	prefix := "\x1b_rex1;361;"
	initial := prefix + `{"type":"resize","cols":80,"rows":24,"owner":"other"}` + "\x1b\\"
	resize := prefix + `{"type":"resize","cols":60,"rows":20,"owner":"me"}` + "\x1b\\"
	wire := []byte(initial + string(before) + resize + string(after))
	for split := 0; split <= len(wire); split++ {
		stream := &terminalStream{clientID: "me", size: terminalSizeRequest{cols: 60, rows: 20}, filter: metadataFilter{prefix: []byte(prefix)}}
		cache := replayCache{stream: stream}
		cache.start(frame)
		var output, reset, live []byte
		var candidate *gridCandidate
		emit := func(replay bool, p []byte) error {
			if replay {
				if reset != nil {
					t.Fatal("duplicate replay")
				}
				reset = p
			} else if reset == nil {
				output = append(output, p...)
			} else {
				live = append(live, p...)
			}
			return nil
		}
		visit := func(p []byte, meta bool) error {
			if meta {
				if c := stream.candidate.Load(); c != nil {
					candidate = c
				}
				return cache.metadata(p, emit)
			}
			cache.appendOutput(p)
			return emit(false, p)
		}
		for _, part := range [][]byte{wire[:split], wire[split:]} {
			if err := stream.filter.feed(part, visit); err != nil {
				t.Fatal(err)
			}
		}
		if !bytes.Equal(output, before) || !bytes.Equal(live, after) || !bytes.Equal(reset, expected) ||
			candidate == nil || len(candidate.applied) != 1 || !<-candidate.applied || stream.candidate.Load() != nil ||
			cache.frame != nil || cache.output != nil {
			t.Fatalf("broken handoff at split %d, got %q and %q around %d replay bytes", split, output, live, len(reset))
		}
	}
}

func TestReplayCacheFallbacks(t *testing.T) {
	s := &terminalStream{clientID: "me", size: terminalSizeRequest{cols: 60, rows: 20}}
	c := replayCache{stream: s}
	marker := func(data string) {
		if err := c.metadata([]byte(data), func(bool, []byte) error { t.Fatal("unexpected replay"); return nil }); err != nil {
			t.Fatal(err)
		}
	}
	for _, event := range []string{
		`{"type":"resize","cols":60,"rows":20,"owner":"other"}`,
		`{"type":"resize","cols":80,"rows":24,"owner":"me"}`,
		`{"type":"resize","cols":0,"rows":0,"owner":"other"}`,
		`{"type":"resize","cols":80,"rows":24}`,
		`{invalid`,
	} {
		c.start([]byte("frame"))
		marker(event)
		if c.frame != nil || s.candidate.Load() != nil {
			t.Fatal("retained unsupported source", event)
		}
	}
	c.start(make([]byte, maxReplayFrame+1))
	if c.frame != nil {
		t.Fatal("retained large snapshot")
	}
	for _, scenario := range []string{"missing", "large", "other", "decode"} {
		c.start([]byte("bad frame"))
		if scenario == "missing" {
			c.appendOutput([]byte("unmarked"))
			if c.frame != nil {
				t.Fatal("kept unmarked output")
			}
			continue
		}
		marker(`{"type":"resize","cols":80,"rows":24,"owner":"other"}`)
		candidate := s.candidate.Load()
		switch scenario {
		case "large":
			c.appendOutput(make([]byte, maxReplayOutput+1))
		case "other":
			marker(`{"type":"resize","cols":80,"rows":35,"owner":"third"}`)
		case "decode":
			marker(`{"type":"resize","cols":60,"rows":20,"owner":"me"}`)
		}
		if c.frame != nil || s.candidate.Load() != nil || candidate == nil ||
			len(candidate.applied) != 1 || <-candidate.applied {
			t.Fatal("did not request fresh snapshot", scenario)
		}
	}
}

// A full-screen TUI can change color, scroll a small region and continue
// a UTF-8 scalar while different viewers control the same PTY. Compare each
// recovered screen to a Ghostty parser that has been live the whole time.
func TestRepeatedGridReplay(t *testing.T) {
	src := newScreen(80, 24)
	defer src.free()
	src.write([]byte("\x1b[32mprompt>\x1b[0m\x1b[?1049h\x1b[?1006h\x1b[Htable\x1b[5;12r"))
	frame := src.render(3)
	if frame == nil {
		t.Skip("requires libghostty")
	}
	size := terminalSizeRequest{cols: 80, rows: 24}
	s := &terminalStream{clientID: "desk", size: size}
	c := replayCache{stream: s, shared: true}
	c.start(frame)
	redraws := 0
	marker := func(who string, cols, rows int) {
		t.Helper()
		msg := encoded(M{"type": "resize", "owner": who, "cols": cols, "rows": rows})
		err := c.metadata(msg, func(reset bool, data []byte) error {
			if !reset || who != "desk" {
				t.Fatalf("unexpected display reset for %q", who)
			}
			if want := replaySnapshot(src.render(3), size); !bytes.Equal(data, want) {
				t.Fatalf("recovered grid %d diverged from continuous output\ngot %q\nwant %q", redraws, data, want)
			}
			redraws++
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	write := func(data string) {
		src.write([]byte(data))
		c.appendOutput([]byte(data))
	}
	marker("desk", 80, 24)
	for round := 1; round <= 5; round++ {
		write("\x1b[12;1H\n\x1b[38;2;17;")
		src.resize(61, 20)
		marker("peer", 61, 20)
		claim := s.candidate.Load()
		if claim == nil || s.aligned.Load() {
			t.Fatal("lost foreign resize")
		}
		write("23;69m\x1b[12;60HABCD\x1b[0m\x1b[8;4H\xe7")
		src.resize(70, 21)
		marker("peer", 70, 21)
		write("\x95\x8c\x1b[12;1H\n\x1b[5;")
		src.resize(80, 24)
		marker("desk", 80, 24)
		if redraws != round || !s.aligned.Load() || s.candidate.Load() != nil ||
			len(claim.applied) != 1 || !<-claim.applied {
			t.Fatalf("handoff %d was not applied exactly once", round)
		}
		write("12r")
	}
	c.appendOutput(make([]byte, maxSharedOutput))
	if c.frame != nil || c.output != nil || c.changes != nil || !s.aligned.Load() {
		t.Fatal("an aligned display needs no retained history above the limit")
	}
	marker("peer", 61, 20)
	if s.aligned.Load() || s.candidate.Load() != nil {
		t.Fatal("used evicted history")
	}
}
