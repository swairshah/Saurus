package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const maxInserted = 128

type uploadBatch struct {
	block   *Block
	entries []*transfer
	arrived []bool
	expires time.Time
}

// Only upload files whose paths have not been delivered to the shell are temporary.
func (b *uploadBatch) discard() {
	for i, item := range b.entries {
		if item != nil && b.arrived[i] {
			item.discardUpload()
		}
	}
}
func (tr *transfer) discardUpload() {
	if tr.archive || !tr.upload || tr.path == "" {
		return
	}
	os.Remove(tr.path)
	os.Remove(filepath.Dir(tr.path)) // only an empty generated transfer directory
}
func insertName(raw string) (string, error) {
	name := filepath.Base(raw)
	if name == "" || name == "." || name == ".." || name == "/" || strings.IndexFunc(name, unicode.IsControl) >= 0 || len(name) > 255 {
		return "", fmt.Errorf("invalid file name")
	}
	return name, nil
}
func (p *Peer) reserveUpload(b *Block, tr *transfer, a M) error {
	key := str(a, "batch")
	if key == "" {
		if num(a, "index", 0) != 0 || num(a, "count", 1) != 1 {
			return fmt.Errorf("missing batch ID")
		}
		return nil
	}
	count, index := num(a, "count", 0), num(a, "index", -1)
	if len(key) > 128 || count != float64(int(count)) || index != float64(int(index)) || count < 1 || count > maxInserted || index < 0 || index >= count {
		return fmt.Errorf("invalid batch coordinates")
	}
	if p.uploads == nil {
		p.uploads = map[string]*uploadBatch{}
	}
	for name, batch := range p.uploads {
		if batch.block.closed || time.Now().After(batch.expires) {
			batch.discard()
			delete(p.uploads, name)
		}
	}
	batch := p.uploads[key]
	if batch == nil {
		if len(p.uploads) >= 64 {
			return fmt.Errorf("too many pending batches")
		}
		batch = &uploadBatch{block: b, entries: make([]*transfer, int(count)), arrived: make([]bool, int(count))}
		p.uploads[key] = batch
	}
	if batch.block != b || len(batch.entries) != int(count) || batch.entries[int(index)] != nil {
		return fmt.Errorf("inconsistent file batch")
	}
	tr.batch = key
	tr.index = int(index)
	batch.entries[tr.index] = tr
	batch.expires = time.Now().Add(time.Hour)
	return nil
}

// Complete under the server lock. Only the last arrival can insert the paths.
func (p *Peer) completeUpload(b *Block, tr *transfer) error {
	select {
	case <-p.done:
		return fmt.Errorf("uploader disconnected")
	default:
	}
	entries := []*transfer{tr}
	if tr.batch != "" {
		group := p.uploads[tr.batch]
		if group == nil || group.block != b || tr.index >= len(group.entries) || group.entries[tr.index] != tr || group.arrived[tr.index] {
			return fmt.Errorf("expired file batch")
		}
		group.arrived[tr.index] = true
		for _, received := range group.arrived {
			if !received {
				return nil
			}
		}
		entries = group.entries
	}
	// Each attachment is one shell argument. Leave a separator for the
	// next paste or keystroke and bracket the entire batch just once.
	var paths strings.Builder
	for _, item := range entries {
		if item.path == "" || !utf8.ValidString(item.path) || strings.IndexFunc(item.path, unicode.IsControl) >= 0 {
			return fmt.Errorf("invalid upload directory")
		}
		for _, c := range item.path {
			if strings.ContainsRune(" !\"#$&'()*;<>?[\\]`{|}~", c) {
				paths.WriteByte('\\')
			}
			paths.WriteRune(c)
		}
		paths.WriteByte(' ')
	}
	data, err := b.ghost.paste(paths.String())
	if err != nil {
		return err
	}
	if e := b.write(data); e != nil {
		return e
	}
	delete(p.uploads, tr.batch)
	return nil
}

type insertFile struct {
	Name string `json:"name"`
	Size int64  `json:"size"`
}

// Read files on the client, even when the bridge itself runs on an SSH host.
// Keep the target and control connection fixed for the whole batch.
func insertFiles(host, sid, bid string, paths []string) error {
	if sid == "" || bid == "" || len(paths) == 0 || len(paths) > maxInserted {
		return fmt.Errorf("use insert -s SESSION -b BLOCK -- FILE ... (up to %d files)", maxInserted)
	}
	var sources []io.Reader
	var files []insertFile
	for _, path := range paths {
		info, e := os.Stat(path)
		if e != nil {
			return e
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("choose regular files")
		}
		name, e := insertName(path)
		if e != nil {
			return e
		}
		f, e := os.Open(path)
		if e != nil {
			return e
		}
		defer f.Close()
		current, e := f.Stat()
		if e != nil || !os.SameFile(info, current) {
			return fmt.Errorf("file changed before opening")
		}
		files = append(files, insertFile{name, current.Size()})
		sources = append(sources, &exactReader{io.LimitedReader{R: f, N: current.Size()}})
	}
	exe, e := os.Executable()
	if e != nil {
		return e
	}
	args := []string{"insert-stream", "-s", sid, "-b", bid}
	if host != "" {
		args = append([]string{"-S", host}, args...)
	}
	child := exec.Command(exe, args...)
	header := strings.NewReader(string(encoded(files)) + "\n")
	child.Stdin = io.MultiReader(append([]io.Reader{header}, sources...)...)
	child.Stdout = os.Stdout
	child.Stderr = os.Stderr
	return child.Run()
}

type exactReader struct{ io.LimitedReader }

func (r *exactReader) Read(p []byte) (int, error) {
	n, e := r.LimitedReader.Read(p)
	if e == io.EOF && r.N > 0 {
		e = io.ErrUnexpectedEOF
	}
	return n, e
}

func insertStream(c *websocket.Conn, host, sid, bid string, input io.Reader) error {
	reader := bufio.NewReaderSize(input, 256<<10)
	header, e := reader.ReadSlice('\n')
	var files []insertFile
	if e != nil || json.Unmarshal(header, &files) != nil || len(files) == 0 || len(files) > maxInserted || sid == "" || bid == "" {
		return fmt.Errorf("invalid file manifest")
	}
	for _, file := range files {
		if _, err := insertName(file.Name); err != nil || file.Size < 0 || file.Size > 1<<52 {
			return fmt.Errorf("invalid file entry")
		}
	}
	batch := uuid.NewString()
	for i, file := range files {
		args := M{"name": file.Name, "size": file.Size, "ref": id("upload")}
		if len(files) > 1 {
			args["index"] = i
			args["count"] = len(files)
			args["batch"] = batch
		}
		r, e := rpc(c, terminal+".upload_begin", M{"session_id": sid, "block_id": bid, "args": args})
		if e != nil {
			return e
		}
		stream, e := openStream(host, str(r, "ticket"))
		if e != nil {
			return e
		}
		_, e = io.CopyN(stream, reader, file.Size)
		if e == nil {
			e = stream.finish()
		}
		if e == nil {
			e = stream.ack()
		}
		stream.conn.Close()
		if e != nil {
			return e
		}
	}
	return nil
}
