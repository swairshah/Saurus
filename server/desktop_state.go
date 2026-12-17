package main

import (
	"crypto/sha256"
	"encoding/json"
	"maps"
)

// Session revisions cover layout edits but not every title, progress or
// program update. Compare the complete serialized row. Retain only digests
// for the immediately preceding frame on this particular subscription.
type desktopHashes struct {
	sessions map[string][sha256.Size]byte
	config   [sha256.Size]byte
}

type desktopSubscription struct {
	revision uint64
	last     desktopHashes
}

type desktopFrame struct {
	message M
	hashes  desktopHashes
	ids     []string
	rows    []json.RawMessage
	config  json.RawMessage
}

func newDesktopFrame(message M) *desktopFrame {
	f := &desktopFrame{message: message, config: encoded(message["config"])}
	f.hashes.config = sha256.Sum256(f.config)
	f.hashes.sessions = make(map[string][sha256.Size]byte)
	add := func(id string, row any) {
		data := encoded(row)
		f.ids = append(f.ids, id)
		f.rows = append(f.rows, data)
		f.hashes.sessions[id] = sha256.Sum256(data)
	}
	switch state := message["state"].(type) {
	case State:
		for _, s := range state.Sessions {
			add(s.ID, s)
		}
	case M: // Rex's public bridge assembles rows from the attached views.
		for _, row := range state["sessions"].([]M) {
			add(str(row, "session_id"), row)
		}
	}
	return f
}

// The array is always in authoritative order. A changed or newly added
// session is an object. An unchanged one is a reference to the last frame.
// An ID absent from this array is removed, including on close and Undo.
func (s *desktopSubscription) next(f *desktopFrame, active string) M {
	message := maps.Clone(f.message)
	if s.revision != 0 {
		message["state_base"] = s.revision
	}
	s.revision++
	message["state_revision"] = s.revision
	if s.revision > 1 && s.last.config == f.hashes.config {
		delete(message, "config")
	} else {
		message["config"] = f.config
	}
	rows := make([]any, len(f.ids))
	for i, id := range f.ids {
		if prior, ok := s.last.sessions[id]; ok && prior == f.hashes.sessions[id] {
			rows[i] = id
		} else {
			rows[i] = f.rows[i]
		}
	}
	switch state := f.message["state"].(type) {
	case State:
		state.Active = active
		message["state"] = struct {
			State
			Rows []any `json:"sessions"`
		}{state, rows}
	case M:
		out := maps.Clone(state)
		out["sessions"] = rows
		message["state"] = out
	}
	s.last = f.hashes
	return message
}

func (p *Peer) subscribeDesktop(d *Server, deltas bool) {
	active := d.desktopSession(p)
	state := d.desktopState(active)
	p.subscription = nil
	if deltas {
		p.subscription = &desktopSubscription{}
		state = p.subscription.next(newDesktopFrame(state), active)
	}
	p.send(encoded(state))
}
