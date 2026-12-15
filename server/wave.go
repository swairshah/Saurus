package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"time"

	"github.com/gorilla/websocket"
)

type pcmFormat struct{ rate, channels int }

var microphonePCM = pcmFormat{16000, 1}
var speakerPCM = pcmFormat{48000, 2}

func (p pcmFormat) header(n uint32) []byte {
	raw := make([]byte, 44)
	le := binary.LittleEndian
	copy(raw, "RIFF")
	le.PutUint32(raw[4:], 36+n)
	copy(raw[8:], "WAVEfmt ")
	le.PutUint32(raw[16:], 16)
	le.PutUint16(raw[20:], 1)
	le.PutUint16(raw[22:], uint16(p.channels))
	le.PutUint32(raw[24:], uint32(p.rate))
	le.PutUint32(raw[28:], uint32(p.rate*2*p.channels))
	le.PutUint16(raw[32:], uint16(2*p.channels))
	le.PutUint16(raw[34:], 16)
	copy(raw[36:], "data")
	le.PutUint32(raw[40:], n)
	return raw
}

func (p pcmFormat) readWave(src io.Reader) (*io.LimitedReader, error) {
	var hdr [16]byte
	le := binary.LittleEndian
	if _, err := io.ReadFull(src, hdr[:12]); err != nil || string(hdr[:4]) != "RIFF" || string(hdr[8:12]) != "WAVE" {
		return nil, fmt.Errorf("expected RIFF/WAVE input")
	}
	remaining := int64(le.Uint32(hdr[4:])) - 4
	haveFormat := false
	for remaining >= 8 {
		if _, err := io.ReadFull(src, hdr[:8]); err != nil {
			return nil, err
		}
		n := int64(le.Uint32(hdr[4:]))
		remaining -= 8 + n + (n & 1)
		if remaining < 0 {
			return nil, fmt.Errorf("WAV chunk exceeds declared size")
		}
		switch string(hdr[:4]) {
		case "fmt ":
			if n < 16 {
				return nil, fmt.Errorf("missing WAV format")
			}
			if _, err := io.ReadFull(src, hdr[:16]); err != nil {
				return nil, err
			}
			if le.Uint16(hdr[:]) != 1 || int(le.Uint16(hdr[2:])) != p.channels || int(le.Uint32(hdr[4:])) != p.rate || le.Uint16(hdr[14:]) != 16 || int(le.Uint16(hdr[12:])) != 2*p.channels {
				return nil, fmt.Errorf("expected 16-bit PCM at %d Hz with %d channel(s)", p.rate, p.channels)
			}
			haveFormat = true
			n -= 16
		case "data":
			if !haveFormat || n%int64(2*p.channels) != 0 {
				return nil, fmt.Errorf("invalid WAV data format or length")
			}
			return &io.LimitedReader{R: src, N: n}, nil
		}
		if _, err := io.CopyN(io.Discard, src, n+(n&1)); err != nil {
			return nil, err
		}
	}
	return nil, fmt.Errorf("missing WAV audio data")
}

func (p pcmFormat) transmit(ws *websocket.Conn, r io.Reader) error {
	frame := make([]byte, 2*p.rate*p.channels/50)
	next := time.Now()
	for {
		n, err := io.ReadFull(r, frame)
		if err != nil && err != io.ErrUnexpectedEOF && err != io.EOF {
			return err
		}
		if n%(p.channels*2) != 0 {
			return fmt.Errorf("partial audio sample")
		}
		if n > 0 {
			time.Sleep(time.Until(next))
			if writeErr := sendAudio(ws, frame[:n]); writeErr != nil {
				return writeErr
			}
			next = next.Add(20 * time.Millisecond)
			if time.Since(next) > 100*time.Millisecond {
				next = time.Now()
			}
		}
		if err != nil {
			break
		}
	}
	if limited, ok := r.(*io.LimitedReader); ok && limited.N != 0 {
		return io.ErrUnexpectedEOF
	}
	if err := sendAudio(ws, nil); err != nil {
		return err
	}
	ws.SetReadDeadline(time.Now().Add(5 * time.Second))
	kind, ack, err := ws.ReadMessage()
	if err != nil {
		return err
	}
	if kind != websocket.BinaryMessage || len(ack) != 0 {
		return fmt.Errorf("invalid end-of-stream response")
	}
	return nil
}

func (p pcmFormat) receive(ws *websocket.Conn, w io.Writer, duration time.Duration) (uint32, error) {
	var n uint32
	ws.SetReadLimit(64 << 10)
	if duration > 0 {
		ws.SetReadDeadline(time.Now().Add(duration))
	} else {
		ws.SetReadDeadline(time.Time{})
	}
	for {
		kind, frame, e := ws.ReadMessage()
		if e != nil {
			if err, ok := e.(interface{ Timeout() bool }); duration > 0 && ok && err.Timeout() {
				return n, nil
			}
			return n, e
		}
		if kind != websocket.BinaryMessage || len(frame)%(p.channels*2) != 0 || uint64(n)+uint64(len(frame))+36 > 1<<32-1 {
			return n, fmt.Errorf("invalid audio frame or WAV size limit exceeded")
		}
		if len(frame) == 0 {
			return n, nil
		}
		wrote, e := w.Write(frame)
		n += uint32(wrote)
		if e != nil {
			return n, e
		}
		if wrote != len(frame) {
			return n, io.ErrShortWrite
		}
	}
}
