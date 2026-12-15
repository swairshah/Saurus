package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"github.com/gorilla/websocket"
	"time"
)

// A WebSocket message may hold a fraction of a record, multiple records, or
// the final record and the first live PTY bytes. Only Ghostty validates and
// decodes the contents of the records.
type snapshotFrame struct {
	bytes  []byte
	offset int
}

const maxSnapshot = 256 << 20

func (s *snapshotFrame) feed(chunk []byte) (frame, rest []byte, err error) {
	if len(chunk) > maxSnapshot-len(s.bytes) {
		return nil, nil, fmt.Errorf("terminal snapshot exceeds size limit")
	}
	s.bytes = append(s.bytes, chunk...)
	if s.offset == 0 {
		if len(s.bytes) < 10 {
			return
		}
		if string(s.bytes[:8]) != "GHOSTSNP" || binary.LittleEndian.Uint16(s.bytes[8:]) != 1 {
			return nil, nil, fmt.Errorf("unsupported terminal snapshot")
		}
		s.offset = 10
	}
	for len(s.bytes)-s.offset >= 10 {
		rec := s.bytes[s.offset:]
		n := int(binary.LittleEndian.Uint32(rec[2:6]))
		if n > maxSnapshot-s.offset-10 {
			return nil, nil, fmt.Errorf("invalid snapshot record size")
		}
		if len(rec) < 10+n {
			return
		}
		s.offset += 10 + n
		if binary.LittleEndian.Uint16(rec) == 6 {
			return s.bytes[:s.offset], s.bytes[s.offset:], nil
		}
	}
	return
}

// Strip only server metadata qualified by the nonce for this connection.
// Other APCs, including graphics, belong to the terminal.
type metadataFilter struct{ prefix, pending []byte }

func (f *metadataFilter) feed(data []byte) []byte {
	if len(f.pending) > 0 {
		data = append(f.pending, data...)
		f.pending = nil
	}
	var out []byte
	for {
		i := bytes.IndexByte(data, 0x1b)
		if i < 0 {
			if out == nil {
				return data
			}
			return append(out, data...)
		}
		out = append(out, data[:i]...)
		data = data[i:]
		if len(data) < len(f.prefix) && bytes.HasPrefix(f.prefix, data) {
			f.pending = bytes.Clone(data)
			return out
		}
		if bytes.HasPrefix(data, f.prefix) {
			if j := bytes.Index(data, []byte("\x1b\\")); j >= 0 && j < 65536 {
				data = data[j+2:]
				continue
			}
			if len(data) < 65536 {
				f.pending = bytes.Clone(data)
				return out
			}
		}
		out = append(out, data[0])
		data = data[1:]
	}
}

type terminalStream struct {
	sid    string
	c      *websocket.Conn
	filter metadataFilter
	size   terminalSizeRequest
}

func (r *publicClient) openTerminal(sid, bid string) (*terminalStream, error) {
	result, err := r.call("data.connect", M{"session_id": sid, "block_id": bid, "data_ref_id": "terminal", "subprotocol": dataProtocol})
	if err != nil {
		return nil, err
	}
	c, welcome, err := openDataStream(r.endpoint, str(result, "ticket"), dataProtocol)
	if err != nil {
		return nil, err
	}
	if len(welcome) != 32 || binary.LittleEndian.Uint64(welcome[24:]) == 0 {
		c.Close()
		return nil, fmt.Errorf("invalid terminal greeting")
	}
	nonce := binary.LittleEndian.Uint64(welcome[24:])
	return &terminalStream{sid: sid, c: c, filter: metadataFilter{prefix: []byte(fmt.Sprintf("\x1b_rex1;%d;", nonce))}}, nil
}
func (s *terminalStream) read(emit func(bool, []byte) error) error {
	defer s.c.Close()
	snapshot := new(snapshotFrame)
	for {
		kind, data, e := s.c.ReadMessage()
		if e != nil {
			return e
		}
		if kind != websocket.BinaryMessage {
			return fmt.Errorf("expected binary terminal message")
		}
		if snapshot != nil {
			frame, rest, err := snapshot.feed(data)
			if err != nil {
				return err
			}
			if frame == nil {
				continue
			}
			replay := replaySnapshot(frame, s.size)
			if replay == nil {
				return fmt.Errorf("could not restore terminal snapshot with libghostty-vt")
			}
			if err = emit(true, replay); err != nil {
				return err
			}
			data = rest
			snapshot = nil
			s.c.SetReadDeadline(time.Time{})
		}
		if plain := s.filter.feed(data); len(plain) > 0 {
			if err := emit(false, plain); err != nil {
				return err
			}
		}
	}
}
