package main

import (
	"bytes"
	"time"

	"github.com/gorilla/websocket"
)

// transfer is non-blocking. A positive count is a whole number of interleaved
// PCM frames, zero means backpressure and a negative value means device loss.
type audioEndpoint interface {
	transfer([]byte) int
	pending() int
	close()
}
type audioBackend interface {
	status(mic bool) M
	open(mic bool) audioEndpoint
}

func (d *Server) audioDriver() audioBackend {
	if d.deviceBackend == nil {
		d.deviceBackend = newAudioBackend(d)
	}
	return d.deviceBackend
}

func audioHello(ws *websocket.Conn) error {
	hello := make([]byte, 32)
	hello[0], hello[24] = 0x81, 1
	return sendAudio(ws, hello)
}

// Reserve the device across all sessions before releasing the server mutex.
// Keep it reserved through Close, including during owner changes.
func (d *Server) serveNativeAudio(ws *websocket.Conn, t ticket, mic bool) {
	b := t.block
	a := &audioPipe{client: ws, closed: make(chan struct{})}
	if d.audioDevices == nil {
		d.audioDevices = make(map[bool]*audioPipe)
	}
	d.audioDevices[mic] = a
	b.audio = a
	backend := d.audioDriver()
	d.Unlock()
	defer func() {
		d.Lock()
		defer d.Unlock()
		delete(d.audioDevices, mic)
		if b.audio == a {
			b.endAudio()
			d.audioChanged(b)
		}
	}()
	adapter := backend.open(mic)
	if adapter == nil {
		sendAudio(ws, []byte{0x82, 1})
		return
	}
	defer adapter.close()
	d.Lock()
	if b.audio != a {
		d.Unlock()
		return
	}
	d.audioChanged(b)
	d.Unlock()
	if audioHello(ws) != nil {
		return
	}
	ws.SetReadLimit(64 << 10)
	frames := make(chan []byte, 4)
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			kind, frame, err := ws.ReadMessage()
			if err != nil || !mic || kind != websocket.BinaryMessage || len(frame)%2 != 0 {
				return
			}
			select {
			case frames <- frame:
			case <-a.closed:
				return
			}
			if len(frame) == 0 {
				<-a.closed
				return
			}
		}
	}()
	status := time.NewTicker(500 * time.Millisecond)
	defer status.Stop()
	previous := encoded(backend.status(mic))
	tick := time.NewTicker(3 * time.Millisecond)
	defer tick.Stop()
	last := time.Now()
	var packet []byte
	var recording [3840]byte // 20 ms of 48 kHz stereo
	if !mic {
		packet = recording[:]
	}
	for {
		var next <-chan []byte
		if mic && packet == nil {
			next = frames
		}
		select {
		case <-a.closed:
			return
		case <-t.owner.done:
			return
		case <-done:
			return
		case <-status.C:
			state := backend.status(mic)
			if !flag(state, "ready", false) {
				return
			}
			if current := encoded(state); !bytes.Equal(previous, current) {
				previous = current
				d.Lock()
				if b.audio == a {
					d.audioChanged(b)
				}
				d.Unlock()
			}
		case packet = <-next:
			last = time.Now()
			if len(packet) == 0 {
				packet = []byte{}
			}
		case <-tick.C:
			if packet == nil {
				continue
			}
			if time.Since(last) > 3*time.Second {
				return
			}
			if len(packet) == 0 {
				n := adapter.pending()
				if n < 0 {
					return
				}
				if n == 0 {
					sendAudio(ws, nil)
					return
				}
				continue
			}
			n := adapter.transfer(packet)
			if n < 0 || n > len(packet) {
				return
			}
			if n == 0 {
				continue
			}
			last = time.Now()
			packet = packet[n:]
			if len(packet) == 0 {
				if mic {
					packet = nil
					continue
				}
				if sendAudio(ws, recording[:]) != nil {
					return
				}
				packet = recording[:]
			}
		}
	}
}
