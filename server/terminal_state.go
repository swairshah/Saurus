package main

import (
	"encoding/base64"
	"fmt"
	"image/color"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type terminalTheme struct {
	colors   [3]int32
	palette  [256]int32
	scheme   string
	metadata []byte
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
	var palette []string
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
		palette = append(palette, entry)
	}
	// Preserve the original RGB spelling and any explicitly supplied scheme.
	// A derived light/dark mode is local to this server's terminal.
	t.metadata = encoded(struct {
		Type       string   `json:"type"`
		Foreground string   `json:"foreground,omitempty"`
		Background string   `json:"background,omitempty"`
		Cursor     string   `json:"cursor,omitempty"`
		Palette    []string `json:"palette,omitempty"`
		Scheme     string   `json:"scheme,omitempty"`
	}{"theme", str(a, "foreground"), str(a, "background"), str(a, "cursor"), palette, t.scheme})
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
	b.publishMetadata(t.metadata, false)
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
