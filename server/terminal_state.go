package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"image/color"
	"net"
	"os/exec"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type terminalTheme struct {
	colors  [3]int32
	palette [256]int32
	scheme  string
}

func parseRGB(text string) (int32, error) {
	if text == "" {
		return -1, nil
	}
	v := strings.TrimPrefix(text, "#")
	n, e := strconv.ParseUint(v, 16, 24)
	if e != nil || len(v) != 6 {
		return 0, fmt.Errorf("expected RRGGBB or #RRGGBB")
	}
	return int32(n), nil
}
func parseTheme(a M) (*terminalTheme, error) {
	t := &terminalTheme{scheme: str(a, "scheme")}
	if t.scheme != "" && t.scheme != "light" && t.scheme != "dark" {
		return nil, fmt.Errorf("invalid color scheme")
	}
	for i, name := range []string{"foreground", "background", "cursor"} {
		c, e := parseRGB(str(a, name))
		if e != nil {
			return nil, e
		}
		t.colors[i] = c
	}
	for i := range t.palette {
		t.palette[i] = -1
	}
	for _, spec := range list(a, "palette") {
		entry, _ := spec.(string)
		key, v, ok := strings.Cut(entry, "=")
		idx, e := strconv.ParseUint(key, 10, 8)
		if !ok || e != nil || v == "" {
			return nil, fmt.Errorf("invalid palette entry")
		}
		rgb, e := parseRGB(v)
		if e != nil {
			return nil, e
		}
		t.palette[idx] = rgb
	}
	if t.scheme == "" {
		t.scheme = "dark"
		if c := t.colors[1]; c >= 0 && 299*(c>>16)+587*((c>>8)&255)+114*(c&255) >= 128000 {
			t.scheme = "light"
		}
	}
	return t, nil
}
func rgba(v int32) color.Color {
	if v < 0 {
		return nil
	}
	return color.RGBA{uint8(v >> 16), uint8(v >> 8), uint8(v), 255}
}
func (b *Block) applyTheme(t *terminalTheme) {
	b.ghost.theme(t)
	b.vt.SetDefaultForegroundColor(rgba(t.colors[0]))
	b.vt.SetDefaultBackgroundColor(rgba(t.colors[1]))
	b.vt.SetDefaultCursorColor(rgba(t.colors[2]))
	for i, v := range t.palette {
		if v >= 0 || b.theme != nil && b.theme.palette[i] >= 0 {
			b.vt.SetIndexedColor(i, rgba(v))
		}
	}
	b.theme = t
}

type clip struct {
	blob
	until time.Time
}

func (b *Block) clipboard(body string) (M, bool) {
	_, value, ok := strings.Cut(strings.TrimPrefix(body, "52;"), ";")
	if !ok || value == "?" || len(value) > 4<<20 {
		return nil, false
	}
	data, e := base64.StdEncoding.DecodeString(value)
	if e != nil {
		data, e = base64.RawStdEncoding.DecodeString(value)
	}
	if e != nil || !utf8.Valid(data) {
		return nil, false
	}
	b.nextBlob++
	b.clip = clip{blob{b.nextBlob, string(data)}, time.Now().Add(time.Minute)}
	event := M{"id": b.nextBlob, "total": len(data)}
	if len(data) <= 49152 {
		event["text"] = string(data)
	}
	return event, true
}
func (b *Block) clipboardRead(a M) (M, error) {
	c := b.clip
	if c.id == 0 || time.Now().After(c.until) {
		b.clip = clip{}
		return nil, fmt.Errorf("not_found")
	}
	id := int(num(a, "id", 0))
	if id != 0 && id != c.id {
		return nil, fmt.Errorf("not_found")
	}
	off, limit := int(num(a, "offset", 0)), int(num(a, "max_bytes", 0))
	if limit == 0 {
		limit = 49152
	}
	data, e := part(c.text, off, limit)
	if e != nil {
		return nil, e
	}
	return M{"id": c.id, "data": data, "total": len(c.text), "eof": off+len(data) == len(c.text)}, nil
}

// Query only processes of the selected terminal. There is no network scan or
// bind. Report partial coverage when the foreground job has other children.
func (b *Block) listeningPorts() M {
	response := M{"ports": []M{}, "processes": []M{}, "status": "unsupported"}
	if b.Exited {
		return response
	}
	path, e := exec.LookPath("lsof")
	if e != nil {
		return response
	}
	pids := []string{strconv.Itoa(b.PID)}
	if fg := b.foreground(); fg > 0 && fg != b.PID {
		pids = append(pids, strconv.Itoa(fg))
	}
	ctx, cancel := context.WithTimeout(context.Background(), 1200*time.Millisecond)
	defer cancel()
	out, e := exec.CommandContext(ctx, path, "-nP", "-a", "-p", strings.Join(pids, ","), "-iTCP", "-sTCP:LISTEN", "-Fpcn").Output()
	if e != nil && ctx.Err() != nil {
		return response
	}
	ports, processes := []M{}, []M{}
	now := time.Now().UTC()
	seen := map[string]time.Time{}
	pid := 0
	for _, line := range strings.Split(string(out), "\n") {
		if len(line) <= 1 {
			continue
		}
		switch line[0] {
		case 'p':
			pid, _ = strconv.Atoi(line[1:])
		case 'c':
			processes = append(processes, M{"pid": pid, "name": line[1:]})
		case 'n':
			host, p, e := net.SplitHostPort(line[1:])
			if e != nil {
				continue
			}
			if host == "*" {
				host = "0.0.0.0"
			}
			port, e := strconv.Atoi(p)
			if e != nil {
				continue
			}
			key := fmt.Sprintf("%d/%s", pid, line)
			since := b.ports[key]
			if since.IsZero() {
				since = now
			}
			seen[key] = since
			ports = append(ports, M{"pid": pid, "port": port, "address": host, "protocol": "tcp", "first_seen_at": since})
		}
	}
	b.ports = seen
	return M{"ports": ports, "processes": processes, "status": "partial"}
}
