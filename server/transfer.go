package main

import (
	"crypto/sha256"
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const files = "com.superlogical.fs"
const byteProtocol = "rex.data.bytes.v1"

type transfer struct {
	archive, upload bool
	path            string
	roots, entries  int
	size            int64
	plan            *archivePlan
}

func (d *Server) prepare(peer *Peer, b *Block, method string, a M) (M, error) {
	tr := &transfer{archive: b.Creator == files, upload: method == "upload_begin", size: int64(num(a, "size", 0)), roots: int(num(a, "roots", 0)), entries: int(num(a, "entries", 0))}
	result := M{}
	if tr.upload && tr.size < 0 {
		return nil, fmt.Errorf("negative length")
	}
	switch {
	case tr.archive && tr.upload:
		if tr.roots <= 0 || tr.entries < tr.roots || str(a, "path") == "" {
			return nil, fmt.Errorf("expected upload path and entry counts")
		}
		tr.path = pathAt(b.Cwd, str(a, "path"))
	case tr.archive:
		paths := []string{}
		for _, v := range list(a, "paths") {
			s, _ := v.(string)
			if s == "" {
				return nil, fmt.Errorf("empty source")
			}
			paths = append(paths, s)
		}
		plan, e := planArchive(b.Cwd, paths, flag(a, "recursive", false))
		if e != nil {
			return nil, e
		}
		result = M{"entries": len(plan.entries), "roots": plan.roots, "size": plan.size}
		tr.plan = plan
	case tr.upload:
		name := cleanLabel(filepath.Base(str(a, "name")))
		if name == "." || name == ".." || name == "/" || name == "" {
			return nil, fmt.Errorf("expected a file name")
		}
		if num(a, "count", 1) > 1 {
			return nil, fmt.Errorf("send one file per upload")
		}
		tr.path = filepath.Join(stateDir(), "uploads", id("transfer"), name)
		result["path"] = tr.path
	default:
		tr.path = pathAt(b.Cwd, str(a, "path"))
		info, e := os.Stat(tr.path)
		if e != nil {
			return nil, e
		}
		if !info.Mode().IsRegular() {
			return nil, fmt.Errorf("not a regular file")
		}
		ver := fmt.Sprintf("%x", sha256.Sum256([]byte(fmt.Sprintf("%s/%d/%d", tr.path, info.Size(), info.ModTime().UnixNano()))))
		result = M{"path": tr.path, "name": info.Name(), "size": info.Size(), "version": ver, "modified_at": info.ModTime().UTC()}
		if str(a, "if_none_match") == ver {
			result["not_modified"] = true
			return result, nil
		}
	}
	ticket, e := d.issue(peer, b, tr)
	if e != nil {
		return nil, e
	}
	for k, v := range ticket {
		result[k] = v
	}
	return result, nil
}

type byteSocket struct {
	duplex    bool
	conn      *websocket.Conn
	remaining []byte
	eof       bool
}

func (s *byteSocket) Write(data []byte) (int, error) {
	n := 0
	for len(data) > 0 {
		size := min(len(data), 65536)
		s.conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
		if e := s.conn.WriteMessage(websocket.BinaryMessage, data[:size]); e != nil {
			return n, e
		}
		data = data[size:]
		n += size
	}
	return n, nil
}
func (s *byteSocket) Read(p []byte) (int, error) {
	if s.eof {
		return 0, io.EOF
	}
	if len(s.remaining) == 0 {
		if !s.duplex {
			s.conn.SetReadDeadline(time.Now().Add(30 * time.Second))
		}
		typ, data, e := s.conn.ReadMessage()
		if e != nil {
			return 0, e
		}
		if typ != websocket.BinaryMessage {
			return 0, fmt.Errorf("expected binary data")
		}
		if len(data) == 0 {
			s.eof = true
			return 0, io.EOF
		}
		s.remaining = data
	}
	n := copy(p, s.remaining)
	s.remaining = s.remaining[n:]
	return n, nil
}
func (s *byteSocket) finish() error { return s.conn.WriteMessage(websocket.BinaryMessage, nil) }
func (tr *transfer) send(w io.Writer) error {
	if tr.archive {
		return tr.plan.send(w)
	}
	f, e := os.Open(tr.path)
	if e != nil {
		return e
	}
	defer f.Close()
	_, e = io.Copy(w, f)
	return e
}
func (tr *transfer) receive(r io.Reader) error {
	if !tr.archive {
		dir := filepath.Dir(tr.path)
		if e := os.MkdirAll(dir, 0700); e != nil {
			return e
		}
		f, e := os.CreateTemp(dir, ".incoming-")
		if e != nil {
			return e
		}
		defer os.Remove(f.Name())
		n, e := io.Copy(f, io.LimitReader(r, tr.size+1))
		closed := f.Close()
		if e != nil {
			return e
		}
		if closed != nil {
			return closed
		}
		if n != tr.size {
			return fmt.Errorf("unexpected upload length")
		}
		return os.Rename(f.Name(), tr.path)
	}
	parent := filepath.Dir(tr.path)
	if st, e := os.Stat(tr.path); e == nil && st.IsDir() {
		parent = tr.path
	}
	stage, e := os.MkdirTemp(parent, ".saurus-copy-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(stage)
	if e := unpack(r, stage, tr.roots, tr.entries, tr.size); e != nil {
		return e
	}
	if _, e := io.Copy(io.Discard, r); e != nil {
		return e
	}
	// A complete tar may be followed by a failure (for example a
	// source file changed). Wait for the sender's success before replacing files.
	if socket, ok := r.(*byteSocket); ok && !tr.upload {
		if e := socket.ack(); e != nil {
			return e
		}
	}
	return commitTree(stage, tr.path, tr.roots)
}
func (d *Server) bytes(conn *websocket.Conn, t ticket) {
	conn.SetReadLimit(4 << 20)
	hello := make([]byte, 32)
	hello[0] = 0x81
	hello[24] = 1
	if e := conn.WriteMessage(websocket.BinaryMessage, hello); e != nil {
		return
	}
	stream := &byteSocket{conn: conn}
	tr := t.transfer
	var e error
	if tr.upload {
		e = tr.receive(stream)
		if e == nil && !tr.archive {
			d.Lock()
			e = t.block.write([]byte("'" + strings.ReplaceAll(tr.path, "'", "'\\''") + "'"))
			d.Unlock()
		}
	} else {
		e = tr.send(stream)
	}
	code, reason := websocket.CloseNormalClosure, ""
	if e == nil {
		stream.finish()
	} else {
		code = websocket.CloseInternalServerErr
		reason = "file transfer failed"
	}
	conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(code, reason), time.Now().Add(2*time.Second))
}
func (d *Server) releaseTransientBlocks(peer *Peer) {
	for _, s := range d.Sessions {
		changed := false
		s.Detached = slices.DeleteFunc(s.Detached, func(b *Block) bool {
			if (b.Creator != files && b.Creator != tunnel) || b.Owner != peer.ID {
				return false
			}
			d.discard([]string{b.ID})
			changed = true
			return true
		})
		if changed {
			d.event("session_view_changed", M{"session_id": s.ID})
		}
	}
}
