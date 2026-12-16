package main

import (
	"encoding/json"
	"io"
	"strings"
	"sync"
)

// When the Mac opens a session, read the other terminals without claiming
// their grids or sending input. Keep the snapshot in its native format until
// AppKit measures the destination. Limit both concurrent opens and memory.
const maxPrefetchedPanes = 16
const prefetchPrefix = "desktop:prefetch:"

type prefetchedPane struct {
	sid, bid, request string
	stop              chan struct{}

	// The socket reader and the desktop loop meet once, when a pane is
	// selected. Each byte goes into either the initial replay or live output.
	mu            sync.Mutex
	dial          *terminalDial
	stream        *terminalStream
	frame, output []byte
	cols, rows    int
	live, closed  bool
}

func (p *prefetchedPane) ready() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.frame != nil && !p.closed
}

// A complete native snapshot contains the active screen and current modes.
// Do not probe the network again while AppKit measures a matching tab.
func (d *publicDesktop) hasPreview(sid, bid string) bool {
	p := d.previews[bid]
	return p != nil && p.sid == sid && p.ready()
}

func (p *prefetchedPane) close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.closed = true
		close(p.stop)
		p.frame, p.output = nil, nil
		if p.dial != nil {
			p.dial.cancel()
		}
		if p.stream != nil {
			p.stream.c.Close()
		}
	}
}

func (p *prefetchedPane) capture(frame []byte) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || cap(frame) > maxReplayFrame {
		return io.ErrClosedPipe
	}
	p.frame = frame
	return nil
}

func (p *prefetchedPane) feed(data []byte, metadata bool, emit func([]byte) error) error {
	p.mu.Lock()
	if p.live {
		p.mu.Unlock()
		if metadata {
			return nil
		}
		return emit(data)
	}
	defer p.mu.Unlock()
	if p.closed {
		return io.ErrClosedPipe
	}
	if metadata {
		var m struct {
			Type       string
			Cols, Rows int
		}
		if json.Unmarshal(data, &m) != nil {
			p.frame = nil
			return io.ErrUnexpectedEOF
		}
		if m.Type == "resize" {
			// Output on two different grids cannot be concatenated.
			if m.Cols < 1 || m.Rows < 1 || p.cols != 0 && (p.cols != m.Cols || p.rows != m.Rows) {
				p.frame = nil
				return io.ErrUnexpectedEOF
			}
			p.cols, p.rows = m.Cols, m.Rows
		}
		return nil
	}
	if len(data) > maxReplayOutput-len(p.output) {
		p.frame = nil
		return io.ErrShortBuffer
	}
	p.output = append(p.output, data...)
	return nil
}

func (p *prefetchedPane) activate(size terminalSizeRequest) (*terminalStream, []byte, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.frame == nil || size.cols < 2 || size.rows < 2 {
		return nil, nil, false
	}
	replay, alternate := decodeReplay(p.frame, p.output, size, true)
	if len(replay) == 0 {
		return nil, nil, alternate
	}
	p.live = true
	p.frame, p.output = nil, nil
	return p.stream, replay, alternate
}

// Only the desktop loop changes the prefetch set. Late ticket replies from
// another session are ignored, even when a tab has already been revisited.
func (d *publicDesktop) prefetch(sid string) error {
	d.previewSession = sid
	wanted := map[string]bool{}
	if sid != "" && d.attached[sid] {
		for _, w := range asMaps(d.views[sid], "windows") {
			for _, layer := range asMaps(w, "layers") {
				for _, b := range asMaps(layer, "blocks") {
					id := str(b, "block_id")
					if id != "" && d.streams[id] == nil && str(b, "creator_name") == terminal && len(wanted) < maxPrefetchedPanes {
						wanted[id] = true
					}
				}
			}
		}
	}
	for bid, p := range d.previews {
		if !wanted[bid] || sid != p.sid {
			p.close()
			delete(d.previews, bid)
		}
	}
	if len(wanted) > 0 && d.previews == nil {
		d.previews = map[string]*prefetchedPane{}
		d.openSlots = make(chan struct{}, maxTerminalOpens)
	}
	for bid := range wanted {
		if d.previews[bid] != nil {
			continue
		}
		id, err := d.sendControl(prefetchPrefix, "data.connect", M{"session_id": sid, "block_id": bid, "data_ref_id": "terminal", "subprotocol": dataProtocol})
		if err != nil {
			return err
		}
		d.previews[bid] = &prefetchedPane{sid: sid, bid: bid, request: id, stop: make(chan struct{})}
	}
	return nil
}

func (d *publicDesktop) prefetchReply(id string, response M) bool {
	if !strings.HasPrefix(id, prefetchPrefix) {
		return false
	}
	for _, p := range d.previews {
		if p.request == id {
			p.request = ""
			if ticket := str(obj(response, "payload"), "ticket"); ticket != "" && response["error"] == nil {
				go d.readAhead(p, ticket)
			}
			break
		}
	}
	return true
}

func (d *publicDesktop) readAhead(p *prefetchedPane, ticket string) {
	select {
	case d.openSlots <- struct{}{}:
	case <-p.stop:
		return
	}
	release := sync.OnceFunc(func() { <-d.openSlots })
	defer release()
	defer p.close()
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.dial = d.startTerminalDial()
	p.mu.Unlock()
	s, err := d.greetTerminal(p.sid, p.dial, ticket)
	if err != nil {
		return
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		s.c.Close()
		return
	}
	p.stream = s
	p.mu.Unlock()
	emit := func(data []byte) error {
		return d.queuePacket(streamPacket{source: s, id: p.bid, data: data})
	}
	err = s.readTerminal(maxReplayFrame, func(frame []byte) error {
		release()
		return p.capture(frame)
	}, func(data []byte, metadata bool) error {
		return p.feed(data, metadata, emit)
	})
	p.close()
	if p.live {
		d.queuePacket(streamPacket{source: s, id: p.bid, err: err})
	}
}
