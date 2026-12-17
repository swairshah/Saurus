package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf8"

	"golang.org/x/sys/unix"
)

type blob struct {
	id   int
	text string
}

// Offsets are bytes in the raw stream. The limit, however, applies to the
// escaped representation on the JSON wire. Never split a Unicode scalar.
func part(text string, offset, limit int) (string, error) {
	if offset < 0 || offset > len(text) || (offset < len(text) && !utf8.RuneStart(text[offset])) {
		return "", fmt.Errorf("bad offset")
	}
	if limit < 0 {
		return "", fmt.Errorf("negative max_bytes")
	}
	if limit == 0 {
		return text[offset:], nil
	}
	left := min(limit, 983040)
	end := offset
	for _, r := range text[offset:] {
		n := utf8.RuneLen(r)
		cost := n
		switch r {
		case '\n', '\r', '\t', '\b', '\f', '\\', '"':
			cost = 2
		case '<', '>', '&', '\u2028', '\u2029':
			cost = 6
		default:
			if r < 32 {
				cost = 6
			}
		}
		if left < cost {
			if end == offset {
				return "", fmt.Errorf("max_bytes smaller than one character")
			}
			break
		}
		end += n
		left -= cost
	}
	return text[offset:end], nil
}
func (b *Block) capture(text string, a M) (M, error) {
	text = strings.ToValidUTF8(text, "\ufffd")
	chunk, e := part(text, 0, int(num(a, "max_bytes", 0)))
	if e != nil {
		return nil, e
	}
	if len(chunk) > maxMessageBytes || len(encoded(chunk)) > maxMessageBytes-1024 {
		return nil, fmt.Errorf("too_large: set max_bytes")
	}
	if num(a, "max_bytes", 0) == 0 {
		return M{"content": chunk}, nil
	}
	result := M{"content": chunk, "total": len(text)}
	if len(chunk) == len(text) {
		result["eof"] = true
	}
	if len(chunk) != len(text) {
		result["id"] = b.storeBlob(text)
	}
	return result, nil
}

func (b *Block) storeBlob(text string) int {
	b.nextBlob++
	b.blobs = append(b.blobs, blob{b.nextBlob, text})
	for len(b.blobs) > 3 {
		b.blobs[0] = blob{}
		b.blobs = b.blobs[1:]
	}
	return b.nextBlob
}

func (b *Block) readBlob(a M) (M, error) {
	id, offset, limit := int(num(a, "id", 0)), int(num(a, "offset", 0)), int(num(a, "max_bytes", 0))
	if limit == 0 {
		limit = 49152
	}
	for i := len(b.blobs) - 1; i >= 0; i-- {
		item := b.blobs[i]
		if id != 0 && id != item.id {
			continue
		}
		data, e := part(item.text, offset, limit)
		if e != nil {
			return nil, e
		}
		return M{"id": item.id, "data": data, "total": len(item.text), "eof": offset+len(data) == len(item.text)}, nil
	}
	return nil, fmt.Errorf("not_found")
}

func (b *Block) listDir(a M) (M, error) {
	dir := expand(str(a, "path"))
	if !filepath.IsAbs(dir) {
		// A shell or agent can chdir without sending OSC 7. Resolve from
		// its live directory even if the last reported path is stale.
		base := b.Cwd
		if pid := b.foreground(); pid > 0 {
			if _, process := processDetails(pid); filepath.IsAbs(str(process, "cwd")) {
				base = str(process, "cwd")
			}
		}
		dir = filepath.Join(base, dir)
	}
	dir = filepath.Clean(dir)
	limit := int(num(a, "limit", 0))
	if limit < 1 {
		limit = 2000
	}
	userHome := home()
	entries := []M{}
	result := func(status string, truncated bool) M {
		return M{"path": dir, "home": userHome, "status": status, "entries": entries, "truncated": truncated}
	}
	// Do not block on a FIFO when the user types its name as a folder.
	fd, err := unix.Open(dir, unix.O_DIRECTORY|unix.O_RDONLY|unix.O_CLOEXEC, 0)
	if err != nil {
		switch {
		case errors.Is(err, syscall.ENOTDIR):
			return result("not_dir", false), nil
		case os.IsNotExist(err):
			return result("missing", false), nil
		case os.IsPermission(err):
			return result("denied", false), nil
		}
		return nil, fmt.Errorf("listing directory %s: %w", dir, &os.PathError{Op: "open", Path: dir, Err: err})
	}
	folder := os.NewFile(uintptr(fd), dir)
	defer folder.Close()
	prefix := strings.ToLower(str(a, "prefix"))
	files := flag(a, "files", false)
	// The wire limit includes JSON escaping and the two path strings.
	// Enumerate in filesystem order and stop as soon as a match won't
	// fit. The client sorts the returned rows for display.
	remaining := (48 << 10) - 1024 - len(encoded(dir)) - len(encoded(userHome))
	for {
		batch, err := folder.ReadDir(128)
		if err == io.EOF {
			return result("ok", false), nil
		}
		if err != nil {
			return nil, fmt.Errorf("listing directory %s: %w", dir, err)
		}
		for _, f := range batch {
			name := f.Name()
			if prefix != "" && !strings.HasPrefix(strings.ToLower(name), prefix) {
				continue
			}
			isdir := f.IsDir()
			link := f.Type()&os.ModeSymlink != 0
			if link {
				st, err := os.Stat(filepath.Join(dir, name))
				if err != nil {
					continue // no reachable target to open
				}
				isdir = st.IsDir()
			}
			if !isdir && !files {
				continue
			}
			row := M{"name": name}
			if !isdir {
				row["file"] = true
			}
			if link {
				row["symlink"] = true
			}
			remaining -= len(encoded(row)) + 1
			if len(entries) >= limit || remaining <= 0 {
				return result("ok", true), nil
			}
			entries = append(entries, row)
		}
	}
}
func (b *Block) inputMode() (M, error) {
	t, e := unix.IoctlGetTermios(int(b.pty.Fd()), termiosRead)
	if e != nil {
		return nil, e
	}
	return M{"canonical": t.Lflag&unix.ICANON != 0, "signals": t.Lflag&unix.ISIG != 0, "echo": t.Lflag&unix.ECHO != 0}, nil
}

// OSC metadata belongs to the foreground program at the time of the
// report. Block ownership, used for resizing, is a separate client ID.
func (b *Block) reportingProgram() M {
	pid := b.foreground()
	if pid <= 0 {
		return nil
	}
	_, info := processDetails(pid)
	if info == nil {
		return nil
	}
	return M{"pid": pid, "name": info["name"]}
}

func (b *Block) describeProcess(pid int) (int, M) {
	parent, m := processDetails(pid)
	if m == nil {
		return 0, nil
	}
	if m["user_id"] == os.Geteuid() {
		m["user"] = accountName()
		describeInvocation(m, pid)
	}
	if pid == b.PID {
		if b.argv0 != "" {
			m["argv0"] = b.argv0
		}
		if str(m, "cwd") == "" && b.Cwd != "" {
			m["cwd"] = b.Cwd
		}
	}
	return parent, m
}

func (b *Block) process() M {
	out := M{"last_exit": nil, "home": home()}
	if b.Exited {
		out["last_exit"] = M{"exit_code": b.ExitCode}
		return out
	}
	_, child := b.describeProcess(b.PID)
	if child != nil {
		out["child"] = child
	}
	pid := b.foreground()
	if pid == b.PID {
		if child != nil {
			out["foreground"] = child
		}
		return out
	}
	chain := []M{}
	for i := 0; i < 12 && pid > 1 && pid != b.PID; i++ {
		parent, proc := b.describeProcess(pid)
		if proc == nil {
			break
		}
		if i == 0 {
			out["foreground"] = proc
		} else {
			chain = append(chain, proc)
		}
		pid = parent
	}
	if pid == b.PID && child != nil {
		chain = append(chain, child)
	}
	if len(chain) > 0 {
		out["ancestors"] = chain
	}
	return out
}
