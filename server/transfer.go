package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const files = "com.superlogical.fs"
const byteProtocol = "rex.data.bytes.v1"

type transfer struct {
	batch           string
	index           int
	archive, upload bool
	exclusive       bool
	path            string
	roots, entries  int
	size            int64
	plan            *archivePlan
}

func (d *Server) prepare(peer *Peer, b *Block, method string, a M) (M, error) {
	tr := &transfer{archive: b.Creator == files, upload: method == "upload_begin", size: int64(num(a, "size", 0)), roots: int(num(a, "roots", 0)), entries: int(num(a, "entries", 0))}
	result := M{}
	if !tr.archive {
		prefix := strings.TrimSuffix(method, "_begin") + ":"
		ref := str(a, "ref")
		suffix, ok := strings.CutPrefix(ref, prefix)
		if !ok {
			return nil, badRequest(fmt.Sprintf("ref %q does not start with %q", ref, prefix))
		}
		if len(suffix) != 36 || uuid.Validate(suffix) != nil {
			return nil, badRequest(fmt.Sprintf("ref %q does not end with a UUID in canonical form", ref))
		}
	}
	if tr.upload && tr.size < 0 {
		return nil, fmt.Errorf("negative length")
	}
	switch {
	case tr.archive && tr.upload:
		if tr.roots <= 0 || tr.entries < tr.roots {
			return nil, fmt.Errorf("expected positive root and entry counts")
		}
		tr.path = pathAt(b.Cwd, str(a, "path"))
		if b.exclusiveUpload {
			if tr.roots != 1 || filepath.Dir(tr.path) != b.Cwd {
				return nil, fmt.Errorf("expected one item in the selected folder")
			}
			tr.exclusive = true
			if _, err := os.Lstat(tr.path); err == nil {
				return nil, os.ErrExist
			} else if !errors.Is(err, os.ErrNotExist) {
				return nil, err
			}
		}
		result["path"] = tr.path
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
		name, err := insertName(str(a, "name"))
		if err != nil {
			return nil, err
		}
		if _, ok := a["size"]; !ok || tr.size > 1<<52 || num(a, "size", -1) != float64(tr.size) {
			return nil, fmt.Errorf("invalid size")
		}
		tr.path = filepath.Join(stateDir(), "uploads", id("transfer"), name)
		if e := peer.reserveUpload(b, tr, a); e != nil {
			return nil, e
		}
	default:
		tr.path = pathAt(b.Cwd, str(a, "path"))
		info, e := os.Stat(tr.path)
		if errors.Is(e, os.ErrNotExist) {
			return nil, fmt.Errorf("not found: %s does not exist", tr.path)
		}
		if e != nil {
			return nil, e
		}
		if info.IsDir() {
			return nil, fmt.Errorf("not a regular file: %s is a directory", tr.path)
		}
		if !info.Mode().IsRegular() {
			return nil, fmt.Errorf("not a regular file: %s", tr.path)
		}
		result = M{"path": tr.path, "name": info.Name(), "size": info.Size(), "modified_at": info.ModTime()}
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
	receiver  *byteReceiver
	remaining []byte
	eof       bool
}

func (s *byteSocket) Write(data []byte) (int, error) {
	return writeFrames(data, func(chunk []byte) error {
		s.conn.SetWriteDeadline(time.Now().Add(30 * time.Second))
		return s.conn.WriteMessage(websocket.BinaryMessage, chunk)
	})
}
func (s *byteSocket) readFrame() (int, []byte, error) {
	c := s.inputConn()
	if !s.duplex {
		c.SetReadDeadline(time.Now().Add(30 * time.Second))
	}
	return c.ReadMessage()
}

func (s *byteSocket) Read(p []byte) (int, error) {
	if s.eof {
		return 0, io.EOF
	}
	if len(s.remaining) == 0 {
		typ, data, e := s.readFrame()
		// Try once per gap. A rejected position or another loss before
		// the next complete frame must fail the copy, never skip bytes.
		if e != nil && displayInterrupted(e) && s.resumeInput() {
			typ, data, e = s.readFrame()
		}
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
	if s.receiver != nil {
		s.receiver.offset += uint64(n)
	}
	return n, nil
}
func (s *byteSocket) finish() error {
	err := s.conn.WriteMessage(websocket.BinaryMessage, nil)
	if err == nil && s.receiver != nil {
		s.receiver.sentEOF.Store(true)
	}
	return err
}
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
		defer os.Remove(dir) // only succeeds if the generated transfer directory is empty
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
	if st, e := os.Stat(tr.path); !tr.exclusive && e == nil && st.IsDir() {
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
	if tr.exclusive {
		items, err := os.ReadDir(stage)
		if err != nil {
			return err
		}
		if len(items) != 1 {
			return fmt.Errorf("expected one uploaded item")
		}
		return publishDrop(filepath.Join(stage, items[0].Name()), tr.path)
	}
	return commitTree(stage, tr.path, tr.roots)
}
func (d *Server) bytes(conn *websocket.Conn, t ticket, principal string) {
	conn.SetReadLimit(4 << 20)
	output, hello := d.startBytes(conn, principal, nil)
	defer output.stop()
	tr := t.transfer
	output.mu.Lock()
	output.inputDone = !tr.upload
	output.mu.Unlock()
	if e := conn.WriteMessage(websocket.BinaryMessage, hello); e != nil {
		return
	}
	var e error
	if tr.upload {
		// File panes half-close their output on admission. Terminal
		// inserts send just the final close after writing the paste path.
		if tr.archive && output.frame(nil) != nil {
			return
		}
		e = tr.receive(&byteSocket{conn: conn})
		if e == nil && !tr.archive {
			d.Lock()
			e = t.owner.completeUpload(t.block, tr)
			d.Unlock()
			if e != nil {
				tr.discardUpload()
			}
		}
	} else {
		go output.watch(conn)
		e = tr.send(output)
		if e == nil {
			e = output.frame(nil)
		}
	}
	code, reason := websocket.CloseNormalClosure, ""
	if e != nil {
		code = websocket.CloseInternalServerErr
		reason = "file transfer failed"
	}
	if tr.upload {
		output.retire()
		closeData(conn, code, reason)
	} else {
		output.finish(code, reason)
	}
}
func (d *Server) releaseTransientBlocks(peer *Peer) {
	for _, s := range d.Sessions {
		changed := false
		s.Detached = slices.DeleteFunc(s.Detached, func(b *Block) bool {
			// Public file panes can be reclaimed by another attached viewer.
			// Finder drops and legacy, connection-scoped helpers are transient.
			if b.Creator != files || b.Owner != peer.ID || (peer.revision > 0 && !b.exclusiveUpload) {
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
