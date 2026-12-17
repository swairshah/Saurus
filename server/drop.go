package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/gorilla/websocket"
	"golang.org/x/text/unicode/norm"
)

// This helper sends a single Finder item. The application owns the batch,
// cancellation and the final write to the original terminal.
type dropProgress struct {
	Bytes  int64  `json:"bytes"`
	Size   int64  `json:"size"`
	Path   string `json:"path,omitempty"`
	last   time.Time
	events *json.Encoder
}

func (p *dropProgress) Write(data []byte) (int, error) {
	p.Bytes += int64(len(data))
	if time.Since(p.last) >= 100*time.Millisecond {
		p.last = time.Now()
		if err := p.events.Encode(p); err != nil {
			return 0, err
		}
	}
	return len(data), nil
}

func dropNameParts(name string, directory bool) (string, string) {
	ext := filepath.Ext(name)
	if directory || ext == name {
		return name, ""
	}
	return strings.TrimSuffix(name, ext), ext
}

func distinctDropName(name string, directory bool, entries []any) (string, error) {
	// The desktop may be sending to a case-insensitive or normalizing volume.
	key := func(s string) string { return strings.ToLower(norm.NFC.String(s)) }
	used := make(map[string]bool, len(entries))
	for _, item := range entries {
		row, ok := item.(M)
		if !ok || str(row, "name") == "" {
			return "", fmt.Errorf("invalid directory listing")
		}
		used[key(str(row, "name"))] = true
	}
	if !used[key(name)] {
		return name, nil
	}
	base, ext := dropNameParts(name, directory)
	for i := 2; i <= len(used)+2; i++ {
		suffix := fmt.Sprintf(" %d%s", i, ext)
		for len(base) > 0 && len(base)+len(suffix) > 255 {
			_, n := utf8.DecodeLastRuneInString(base)
			base = base[:len(base)-n]
		}
		if base == "" {
			return "", fmt.Errorf("file name too long")
		}
		if candidate := base + suffix; !used[key(candidate)] {
			return candidate, nil
		}
	}
	return "", os.ErrExist
}

// A large folder may not fit in a single list_dir reply. A numbered
// alternative shares the original stem, except near the filename size
// limit. Never rely on an incomplete listing to justify a write.
func chooseDropName(name string, directory bool, lookup func(string) (M, error)) (string, error) {
	stem, _ := dropNameParts(name, directory)
	for {
		// Query the smallest family of names that covers the requested
		// file and its numbered variants, in both Mac normalization forms.
		prefixes := []string{norm.NFC.String(stem)}
		if decomposed := norm.NFD.String(stem); decomposed != prefixes[0] {
			prefixes = append(prefixes, decomposed)
		}
		var matches []any
		for _, prefix := range prefixes {
			result, err := lookup(prefix)
			if err != nil {
				return "", err
			}
			if str(result, "status") != "ok" || flag(result, "truncated", false) {
				return "", fmt.Errorf("could not check existing names beginning with %q", prefix)
			}
			matches = append(matches, list(result, "entries")...)
		}
		candidate, err := distinctDropName(name, directory, matches)
		if err != nil || strings.HasPrefix(candidate, stem) {
			return candidate, err
		}
		// A numbered suffix shortened the stem to fit in 255 bytes.
		// Check again with the shared prefix before using that name.
		for !strings.HasPrefix(candidate, stem) {
			_, n := utf8.DecodeLastRuneInString(stem)
			stem = stem[:len(stem)-n]
		}
	}
}

func dropFile(ctx context.Context, c *websocket.Conn, host, sid, bid, expectedDir string, paths []string, public bool, out io.Writer) error {
	if !strings.HasPrefix(sid, "session:") || !strings.HasPrefix(bid, "block:") || len(paths) != 1 || !filepath.IsAbs(paths[0]) {
		return fmt.Errorf("expected session and pane IDs and one absolute path")
	}
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	name, err := insertName(paths[0])
	if err != nil {
		return err
	}
	info, err := os.Lstat(paths[0])
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() && !info.IsDir() {
		return fmt.Errorf("choose a file or folder, not a link or device")
	}
	if _, err = rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return err
	}
	call := func(method string, args M) (M, error) {
		return rpc(c, terminal+"."+method, M{"session_id": sid, "block_id": bid, "args": args})
	}
	shell := func() (string, int, error) {
		result, err := call("process", M{})
		if err != nil {
			return "", 0, err
		}
		fg := obj(result, "foreground")
		cwd := str(fg, "cwd")
		pid := int(num(fg, "pid", 0))
		if pid <= 0 || !resumeShell(strings.TrimPrefix(str(fg, "name"), "-")) || !filepath.IsAbs(cwd) || strings.IndexFunc(cwd, unicode.IsControl) >= 0 {
			return "", 0, fmt.Errorf("drop files at a shell prompt")
		}
		return filepath.Clean(cwd), pid, nil
	}
	dir, pid, err := shell()
	if err != nil {
		return err
	}
	if expectedDir != "" && filepath.Clean(expectedDir) != dir {
		return errors.New("the shell changed folders before the upload started")
	}
	plan, err := planSources("", paths, true, true)
	if err != nil {
		return err
	}
	if len(plan.entries) == 0 || !os.SameFile(info, plan.entries[0].info) {
		return fmt.Errorf("source changed before upload")
	}
	choose := func(base string) (string, error) {
		return chooseDropName(base, info.IsDir(), func(prefix string) (M, error) {
			return call("list_dir", M{"path": dir, "prefix": prefix, "files": true, "limit": 20000})
		})
	}
	name, err = choose(name)
	if err != nil {
		return err
	}
	dest := filepath.Join(dir, name)
	options := M{"working_dir": dir}
	if !public {
		options["exclusive_upload"] = true
	}
	block, err := rpc(c, "session.new_block", M{"session_id": sid, "flavor": files + ".fs", "label": "File drop", "options": options})
	if err != nil {
		return err
	}
	fileID := str(block, "block_id")
	if fileID == "" {
		return fmt.Errorf("missing file transfer block")
	}
	defer rpc(c, "block.close", M{"session_id": sid, "block_id": fileID})
	ticket, err := rpc(c, "block.method", M{"session_id": sid, "block_id": fileID, "method": "upload_begin",
		"args": M{"ref": id("upload"), "path": dest, "roots": 1, "entries": len(plan.entries), "size": plan.size}})
	if err != nil {
		return err
	}
	if str(ticket, "path") != dest {
		return fmt.Errorf("unexpected upload destination")
	}
	stream, err := openStream(host, str(ticket, "ticket"))
	if err != nil {
		return err
	}
	defer stream.conn.Close()
	cancel := context.AfterFunc(ctx, func() { stream.conn.Close() })
	defer cancel()
	progress := &dropProgress{Size: plan.size, events: json.NewEncoder(out)}
	if _, err = progress.Write(nil); err != nil {
		return err
	}
	if err = plan.sendProgress(stream, progress); err != nil {
		return err
	}
	// The server only commits after the end-of-stream marker. Recheck the
	// prompt and the filename while the archive is still staged. Stock Rex
	// has no atomic no-replace flag on its file block.
	if cwd, now, err := shell(); err != nil {
		return err
	} else if cwd != dir || pid != now {
		return errors.New("shell or working folder changed during upload")
	}
	if next, err := choose(name); err != nil {
		return err
	} else if next != name {
		return fmt.Errorf("%s appeared during upload", name)
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if err = stream.finish(); err != nil {
		return err
	}
	if err = stream.ack(); err != nil {
		return err
	}
	progress.Path = dest
	return progress.events.Encode(progress)
}
