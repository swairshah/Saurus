package main

import "encoding/json"

// A differently sized spectator may become the foreground viewer. Preserve
// the original Ghostty snapshot and a bounded suffix of output, just until
// the first resize. This avoids a second live parser or a network reconnect.
const maxReplayFrame = 4 << 20
const maxReplayOutput = 1 << 20

type gridCandidate struct {
	owner   string
	applied chan bool
}

// Only the stream reader owns the buffers. The control loop may observe
// the immutable candidate and wait for the result of an ownership change.
type replayCache struct {
	stream        *terminalStream
	frame, output []byte
}

func (c *replayCache) start(frame []byte) {
	s := c.stream
	if s.clientID != "" && s.size.cols > 0 && s.size.rows > 0 && cap(frame) <= maxReplayFrame {
		c.frame = frame
	}
}

func (c *replayCache) discard(applied bool) {
	c.frame, c.output = nil, nil
	if candidate := c.stream.candidate.Swap(nil); candidate != nil {
		candidate.applied <- applied
	}
}

func (c *replayCache) appendOutput(data []byte) {
	if c.frame == nil {
		return
	}
	// A peer without an initial size marker cannot provide a resize
	// boundary. Keep the standard fresh-snapshot path available for it.
	if c.stream.candidate.Load() == nil || len(data) > maxReplayOutput-len(c.output) {
		c.discard(false)
		return
	}
	c.output = append(c.output, data...)
}

func (c *replayCache) metadata(data []byte, emit func(bool, []byte) error) error {
	s := c.stream
	if c.frame == nil && !s.aligned.Load() {
		return nil
	}
	var event struct {
		Type, Owner string
		Cols, Rows  int
	}
	if json.Unmarshal(data, &event) != nil {
		s.aligned.Store(false)
		c.discard(false)
		return nil
	}
	if event.Type != "resize" {
		return nil
	}
	if event.Cols <= 0 || event.Rows <= 0 || event.Cols > 1024 || event.Rows > 512 || event.Owner == "" {
		s.aligned.Store(false)
		c.discard(false)
		return nil
	}
	matches := event.Cols == s.size.cols && event.Rows == s.size.rows
	if !matches {
		s.aligned.Store(false)
	}
	if c.frame == nil {
		return nil
	}
	if s.candidate.Load() == nil {
		if event.Owner == s.clientID || matches {
			s.aligned.Store(matches)
			c.discard(false)
		} else {
			s.candidate.Store(&gridCandidate{owner: event.Owner, applied: make(chan bool, 1)})
		}
		return nil
	}
	if event.Owner != s.clientID {
		c.discard(false)
		return nil
	}
	// Input before the server marker belongs to the old dimensions. Apply
	// it there, resize once, then resume the live stream at the very next byte.
	replay := replayAtResize(c.frame, c.output, terminalSizeRequest{cols: event.Cols, rows: event.Rows})
	if len(replay) == 0 {
		c.discard(false)
		return nil
	}
	err := emit(true, replay)
	s.aligned.Store(matches && err == nil)
	c.discard(err == nil)
	return err
}
