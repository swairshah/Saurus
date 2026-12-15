package main

import (
	"fmt"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const (
	audio           = "com.superlogical.audio"
	micProtocol     = "rex.data.audio.microphone.pcm16k.v1"
	speakerProtocol = "rex.data.audio.speaker.pcm48k.stereo.v1"
	deviceProtocol  = "saurus.data.audio.device.v1"
)

var audioAPI = func() M {
	m := creatorAPI("status", audio)
	obj(m, "events")["status_changed"] = M{"type": "object"}
	return m
}()

// Each connection belongs to one block. The optional software device leg
// can only be opened through the local socket and replaces the HAL connection.
type audioPipe struct {
	device, client *websocket.Conn
	ready          chan struct{}
	frames         chan []byte
	drained        chan struct{}
	closed         chan struct{}
}

func (d *Server) audioStatus(b *Block) M {
	a := b.audio
	flavor := strings.TrimPrefix(b.Flavor, audio+".")
	r := M{"flavor": flavor, "ready": a != nil, "backend": "none", "listening": false}
	if a != nil && a.device != nil {
		r["device"] = "Saurus " + flavor
		r["backend"] = "pipe_source"
		if flavor == "microphone" {
			r["listening"] = true
		} else if a.client != nil {
			r["playing"] = true
		}
	} else {
		mic := flavor == "microphone"
		backend := d.audioDriver()
		if managed, ok := backend.(interface{ prepare(bool) }); ok && b.Owner != "" && !b.closed && !b.held && !d.stopping {
			managed.prepare(mic)
		}
		r = backend.status(mic)
		r["flavor"] = flavor
		if other := d.audioDevices[mic]; other != nil && other != a {
			r["ready"] = false
			r["problems"] = []M{{"code": "device_busy", "message": "Another session is using this device."}}
		}
	}
	if b.Owner != "" {
		r["source"] = M{"client_id": b.Owner, "streaming": a != nil && a.client != nil}
	}
	return r
}
func (d *Server) audioChanged(b *Block) {
	data := d.audioStatus(b)
	data["block_id"] = b.ID
	data["session_id"] = b.Session
	d.event("audio.status_changed", data)
}
func (b *Block) endAudio() {
	if a := b.audio; a != nil {
		b.audio = nil
		close(a.closed)
		if a.device != nil {
			a.device.Close()
		}
		if a.client != nil {
			a.client.Close()
		}
	}
}
func (b *Block) audioProtocol(ref string) string {
	if ref == "device" {
		return deviceProtocol
	}
	if b.Flavor == audio+".microphone" {
		return micProtocol
	}
	return speakerProtocol
}
func (d *Server) audioAccess(b *Block, peer *Peer, ref string) bool {
	if b.closed || b.held || b.Creator != audio || peer == nil {
		return false
	}
	if ref == "device" {
		return peer.remote == nil && b.audio == nil
	}
	if ref != "audio" || b.Owner != peer.ID {
		return false
	}
	if b.audio != nil {
		return b.audio.device != nil && b.audio.client == nil
	}
	return flag(d.audioStatus(b), "ready", false)
}
func (d *Server) audioTicket(peer *Peer, b *Block, p M) (any, error) {
	ref := str(p, "data_ref_id")
	if !d.audioAccess(b, peer, ref) {
		return nil, fmt.Errorf("audio endpoint is unavailable or belongs to another client")
	}
	if v := str(p, "subprotocol"); v != "" && v != b.audioProtocol(ref) {
		return nil, badRequest("incorrect audio format")
	}
	return d.issue(peer, b, nil, ref)
}

func sendAudio(ws *websocket.Conn, data []byte) error {
	ws.SetWriteDeadline(time.Now().Add(5 * time.Second))
	return ws.WriteMessage(websocket.BinaryMessage, data)
}

func (d *Server) serveAudio(ws *websocket.Conn, t ticket) {
	// Called under the server lock. Recheck ownership after ticket redemption.
	b := t.block
	if t.audio != b.audio || !d.audioAccess(b, t.owner, t.ref) {
		d.Unlock()
		sendAudio(ws, []byte{0x82, 1})
		return
	}
	device := t.ref == "device"
	mic := b.Flavor == audio+".microphone"
	a := b.audio
	if !device && a == nil {
		d.serveNativeAudio(ws, t, mic)
		return
	}
	if device {
		a = &audioPipe{device: ws, ready: make(chan struct{}), frames: make(chan []byte, 8), drained: make(chan struct{}), closed: make(chan struct{})}
		b.audio = a
	} else {
		a.client = ws
		close(a.ready)
	}
	d.audioChanged(b)
	d.Unlock()
	defer func() {
		d.Lock()
		defer d.Unlock()
		if b.audio == a {
			b.endAudio()
			d.audioChanged(b)
		}
	}()
	if audioHello(ws) != nil {
		return
	}
	ws.SetReadLimit(64 << 10)
	// A single reader watches the receiver too, so a cancelled recording stops
	// an idle producer. Only the producer may send nonempty frames.
	sending := device != mic
	unit := 4
	if mic {
		unit = 2
	}
	readDone := make(chan struct{})
	go func() {
		defer close(readDone)
		for {
			kind, frame, e := ws.ReadMessage()
			if e != nil || kind != websocket.BinaryMessage || !sending || len(frame)%unit != 0 {
				return
			}
			select {
			case a.frames <- frame:
			case <-a.closed:
				return
			}
			if len(frame) == 0 {
				<-a.closed
				return
			}
		}
	}()
	select {
	case <-t.owner.done:
		return
	case <-a.closed:
		return
	case <-readDone:
		return
	case <-a.ready:
	}
	if device && sending && sendAudio(ws, []byte{1}) != nil {
		return
	}
	for {
		var input <-chan []byte
		var finished <-chan struct{}
		if sending {
			finished = a.drained
		} else {
			input = a.frames
		}
		select {
		case <-a.closed:
			return
		case <-t.owner.done:
			return
		case <-readDone:
			return
		case <-finished:
			sendAudio(ws, nil)
			return
		case frame := <-input:
			if sendAudio(ws, frame) != nil {
				return
			}
			if len(frame) == 0 {
				close(a.drained)
				select {
				case <-a.closed:
				case <-t.owner.done:
				case <-time.After(5 * time.Second):
				}
				return
			}
		}
	}
}
