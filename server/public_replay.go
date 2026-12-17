package main

import "encoding/json"

// Preserve one snapshot and a bounded suffix of PTY bytes. For small
// full-screen apps, remember where the grid changed within that suffix.
// This avoids keeping a second parser running for every parked tab.
const maxReplayFrame = 4 << 20
const maxReplayOutput = 1 << 20
const maxSharedFrame = 256 << 10
const maxSharedOutput = 256 << 10
const maxGridChanges = 32

type replayResize struct {
	offset, cols, rows int
}

type gridCandidate struct {
	owner   string
	applied chan bool
}

// Only the stream reader owns the buffers. The control loop may observe
// the immutable candidate and wait for the result of an ownership change.
type replayCache struct {
	stream        *terminalStream
	frame, output []byte
	cols, rows    int
	changes       []replayResize
	shared        bool
}

func (c *replayCache) start(frame []byte) {
	s := c.stream
	c.cols, c.rows = 0, 0
	if s.clientID != "" && s.size.cols > 0 && s.size.rows > 0 && cap(frame) <= maxReplayFrame {
		c.frame = frame
		c.shared = c.shared && cap(frame) <= maxSharedFrame
	}
}

func (c *replayCache) discard(applied bool) {
	c.frame, c.output, c.changes = nil, nil, nil
	c.resolve(applied)
}

func (c *replayCache) resolve(applied bool) {
	if candidate := c.stream.candidate.Swap(nil); candidate != nil {
		candidate.applied <- applied
	}
}

func (c *replayCache) feed(part []byte, metadata bool, emit func(bool, []byte) error) error {
	if metadata {
		return c.metadata(part, emit)
	}
	c.appendOutput(part)
	return emit(false, part)
}

func (c *replayCache) appendOutput(data []byte) {
	if c.frame == nil {
		return
	}
	// A peer without an initial size marker cannot provide a resize
	// boundary. Keep the standard fresh-snapshot path available for it.
	if c.cols == 0 || len(data) > maxReplayOutput-len(c.output) ||
		c.stream.candidate.Load() == nil && len(data) > maxSharedOutput-len(c.output) {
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
		CellWidth   int `json:"cell_width_px"`
		CellHeight  int `json:"cell_height_px"`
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
	if c.cols == 0 {
		c.cols, c.rows = event.Cols, event.Rows
		if s.initialGrid != nil {
			s.initialGrid <- matches && event.Owner == s.clientID &&
				event.CellWidth == s.size.width && event.CellHeight == s.size.height
		}
		if event.Owner == s.clientID || matches {
			s.aligned.Store(matches)
			if !matches || !c.shared {
				c.discard(false)
			}
		} else {
			s.candidate.Store(&gridCandidate{owner: event.Owner, applied: make(chan bool, 1)})
		}
		return nil
	}
	previous := s.candidate.Load()
	if c.cols != event.Cols || c.rows != event.Rows {
		if len(c.changes) >= maxGridChanges {
			c.discard(false)
			return nil
		}
		c.changes = append(c.changes, replayResize{len(c.output), event.Cols, event.Rows})
		c.cols, c.rows = event.Cols, event.Rows
	}
	if event.Owner != s.clientID && !matches {
		if !c.shared {
			c.discard(false)
		} else if previous == nil || previous.owner != event.Owner {
			c.resolve(false)
			s.candidate.Store(&gridCandidate{owner: event.Owner, applied: make(chan bool, 1)})
		}
		return nil
	}
	if previous == nil {
		return nil
	}
	// Replay each output range on the grid it was drawn for, down to the
	// byte before the marker. The next byte goes to the live display.
	replay, _ := decodeReplay(c.frame, c.output, terminalSizeRequest{}, false, c.changes...)
	if len(replay) == 0 {
		c.discard(false)
		return nil
	}
	err := emit(true, replay)
	s.aligned.Store(matches && err == nil)
	if err == nil && c.shared && len(c.output) <= maxSharedOutput {
		c.resolve(true)
	} else {
		c.discard(err == nil)
	}
	return err
}
