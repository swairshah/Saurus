package main

import (
	"errors"
	"fmt"
	"golang.org/x/sys/unix"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf8"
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
	if len(chunk) > 16<<20 || len(encoded(chunk)) > 16<<20-1024 {
		return nil, fmt.Errorf("too_large: set max_bytes")
	}
	result := M{"content": chunk, "total": len(text), "eof": len(chunk) == len(text)}
	if len(chunk) != len(text) {
		b.nextBlob++
		b.blobs = append(b.blobs, blob{b.nextBlob, text})
		for len(b.blobs) > 3 {
			b.blobs[0] = blob{}
			b.blobs = b.blobs[1:]
		}
		result["id"] = b.nextBlob
	}
	return result, nil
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
		dir = filepath.Join(b.Cwd, dir)
	}
	limit := int(num(a, "limit", 0))
	if limit < 1 {
		limit = 2000
	}
	files, err := os.ReadDir(dir)
	status := "ok"
	switch {
	case errors.Is(err, syscall.ENOTDIR):
		status = "not_dir"
	case os.IsNotExist(err):
		status = "missing"
	case os.IsPermission(err):
		status = "denied"
	case err != nil:
		return nil, err
	}
	prefix := strings.ToLower(str(a, "prefix"))
	entries := []M{}
	dirs := []string{}
	truncated := false
	for _, f := range files {
		if !strings.HasPrefix(strings.ToLower(f.Name()), prefix) {
			continue
		}
		isdir := f.IsDir()
		link := f.Type()&os.ModeSymlink != 0
		path := filepath.Join(dir, f.Name())
		if link {
			if st, err := os.Stat(path); err == nil {
				isdir = st.IsDir()
			}
		}
		if !isdir && !flag(a, "files", false) {
			continue
		}
		if len(entries) >= limit {
			truncated = true
			break
		}
		entries = append(entries, M{"name": f.Name(), "file": !isdir, "symlink": link})
		if isdir {
			dirs = append(dirs, path)
		}
	}
	return M{"path": dir, "home": home(), "status": status, "entries": entries, "directories": dirs, "truncated": truncated}, nil
}
func (b *Block) inputMode() (M, error) {
	t, e := unix.IoctlGetTermios(int(b.pty.Fd()), termiosRead)
	if e != nil {
		return nil, e
	}
	return M{"canonical": t.Lflag&unix.ICANON != 0, "signals": t.Lflag&unix.ISIG != 0, "echo": t.Lflag&unix.ECHO != 0}, nil
}
func (b *Block) modes() M {
	screen := "primary"
	if b.vt.IsAltScreen() {
		screen = "alternate"
	}
	modes := []M{}
	for _, m := range []struct {
		n    int
		name string
		def  bool
	}{
		{1, "cursor_keys", false}, {5, "reverse_colors", false}, {6, "origin", false}, {7, "wraparound", true}, {9, "mouse_event_x10", false}, {12, "cursor_blinking", false}, {25, "cursor_visible", true}, {47, "alt_screen", false}, {1000, "mouse_event_normal", false}, {1002, "mouse_event_button", false}, {1003, "mouse_event_any", false}, {1004, "focus_event", false}, {1005, "mouse_format_utf8", false}, {1006, "mouse_format_sgr", false}, {1007, "mouse_alternate_scroll", true}, {1047, "alt_screen_clear_exit", false}, {1049, "alt_screen_save_cursor_clear_enter", false}, {2004, "bracketed_paste", false}, {2026, "synchronized_output", false},
	} {
		v, ok := b.ghost.mode(m.n)
		if !ok && m.n == 25 {
			v, ok = !b.vt.CursorHidden(), true
		}
		if ok {
			modes = append(modes, M{"name": m.name, "number": m.n, "set": v, "default": m.def, "ansi": false})
		}
	}
	return M{"screen": screen, "modes": modes}
}

func (b *Block) process() M {
	out := M{"pid": b.PID, "name": b.Program, "home": home(), "exited": b.Exited, "exit_code": b.ExitCode}
	if b.Exited {
		out["last_exit"] = M{"exit_code": b.ExitCode}
		return out
	}
	child := M{"pid": b.PID, "name": b.Program, "cwd": b.Cwd}
	out["child"] = child
	pid := b.foreground()
	if pid == b.PID {
		out["foreground"] = child
		return out
	}
	chain := []M{}
	for i := 0; i < 12 && pid > 1 && pid != b.PID; i++ {
		parent, name := processName(pid)
		if name == "" {
			break
		}
		proc := M{"pid": pid, "name": name, "cwd": b.Cwd}
		if i == 0 {
			out["foreground"] = proc
		} else {
			chain = append(chain, proc)
		}
		pid = parent
	}
	if pid == b.PID {
		chain = append(chain, child)
	}
	out["ancestors"] = chain
	return out
}
