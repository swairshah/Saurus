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
