package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image/color"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	terminalopts "saurus.local/server/internal/terminal"
)

type terminalTheme struct {
	colors   [3]int32
	palette  [256]int32
	scheme   string
	metadata []byte
}

func parseRGB(name, text string) (int32, error) {
	if text == "" && name != "palette" {
		return -1, nil
	}
	v := strings.TrimPrefix(strings.TrimSpace(text), "#")
	n, e := strconv.ParseUint(v, 16, 24)
	if e != nil || len(v) != 6 {
		return 0, fmt.Errorf("%s color %q must be #RRGGBB or RRGGBB", name, text)
	}
	return int32(n), nil
}
func parseTheme(a M) (*terminalTheme, error) {
	var colors terminalopts.DefaultColors
	if err := json.Unmarshal(encoded(a), &colors); err != nil {
		return nil, badRequest("decoding input: " + err.Error())
	}
	if colors.Scheme != "" && colors.Scheme != "light" && colors.Scheme != "dark" {
		return nil, badRequest(fmt.Sprintf("input: validating: scheme %q must be \"light\" or \"dark\"", colors.Scheme))
	}
	t, err := terminalColors(colors)
	if err != nil {
		return nil, badRequest("input: validating: " + err.Error())
	}
	return t, nil
}

func launchTheme(options M) (*terminalTheme, error) {
	if options["theme"] == nil {
		return nil, nil
	}
	var colors terminalopts.DefaultColors
	if err := json.Unmarshal(encoded(options["theme"]), &colors); err != nil {
		return nil, badRequest("decoding terminal theme: " + err.Error())
	}
	if colors.Foreground == "" && colors.Background == "" && colors.Cursor == "" && len(colors.Palette) == 0 && colors.Scheme == "" {
		return nil, nil
	}
	t, err := terminalColors(colors)
	if err != nil {
		return nil, &requestError{"internal", "creating \"" + terminal + ".shell\": creating terminal: setting terminal default colors: " + err.Error(), 500}
	}
	return t, nil
}

func terminalColors(colors terminalopts.DefaultColors) (*terminalTheme, error) {
	t := &terminalTheme{scheme: colors.Scheme}
	for i, field := range []struct{ name, value string }{
		{"foreground", colors.Foreground},
		{"background", colors.Background},
		{"cursor", colors.Cursor},
	} {
		c, e := parseRGB(field.name, field.value)
		if e != nil {
			return nil, e
		}
		t.colors[i] = c
	}
	for i := range t.palette {
		t.palette[i] = -1
	}
	for _, entry := range colors.Palette {
		key, v, ok := strings.Cut(entry, "=")
		if !ok {
			return nil, fmt.Errorf("palette entry %q must use index=color", entry)
		}
		idx, e := strconv.ParseUint(strings.TrimSpace(key), 10, 8)
		if e != nil {
			return nil, fmt.Errorf("palette index %q must be 0-255", key)
		}
		rgb, e := parseRGB("palette", v)
		if e != nil {
			return nil, e
		}
		t.palette[idx] = rgb
	}
	// Preserve the original RGB spelling and any explicitly supplied scheme.
	// A derived light/dark mode is local to this server's terminal.
	t.metadata = encoded(struct {
		Type string `json:"type"`
		terminalopts.DefaultColors
	}{"theme", colors})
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
	event := M{"id": b.nextBlob, "bytes": len(data)}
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
