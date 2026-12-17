package main

import (
	"fmt"
	"html"
	"strings"

	"github.com/charmbracelet/x/ansi"
)

type captureCell struct{ x, y int }
type captureOptions struct {
	clicks                       int
	mode                         int
	extras                       uint32
	selected, trim, unwrap, rect bool
	start, end                   captureCell
}

// In libghostty-vt bit order, GHOSTTY_FORMATTER_EXTRA_PALETTE through CHARSETS.
var formatterExtras = []string{
	"extra_palette", "extra_modes", "extra_scrolling_region", "extra_tabstops",
	"extra_pwd", "extra_keyboard", "extra_cursor", "extra_style", "extra_hyperlink",
	"extra_protection", "extra_kitty_keyboard", "extra_charsets",
}

func (b *Block) captureRequest(a M) (M, error) {
	var opts captureOptions
	switch str(a, "format") {
	case "", "text":
	case "vt":
		opts.mode = 1
	case "html":
		opts.mode = 2
	default:
		return nil, badRequest("unknown format, expected text, html, or vt")
	}
	if v, ok := a["format"]; ok && v != nil {
		if _, ok := v.(string); !ok {
			return nil, badRequest("expected a string format")
		}
	}
	for i, key := range formatterExtras {
		if a[key] == nil {
			continue
		}
		set, ok := a[key].(bool)
		if !ok {
			return nil, badRequest(key + " must be a boolean")
		}
		if set {
			opts.extras |= 1 << i
		}
	}
	area := obj(a, "area")
	if v := a["area"]; v != nil {
		if _, ok := v.(M); !ok {
			return nil, badRequest("expected an area with from and to points")
		}
	}
	for key, v := range (M{"trim": a["trim"], "unwrap": a["unwrap"], "rectangle": area["rectangle"]}) {
		if _, ok := v.(bool); v != nil && !ok {
			return nil, badRequest(key + " must be a boolean")
		}
	}
	if v := a["max_bytes"]; v != nil {
		n, ok := v.(float64)
		if !ok || n < 0 || n != float64(int(n)) {
			return nil, badRequest("expected a non-negative integer max_bytes")
		}
	}

	history, cx, cy, native := b.ghost.capturePosition()
	if !native {
		pos := b.vt.CursorPosition()
		cx, cy = pos.X, pos.Y
		if !b.vt.IsAltScreen() {
			history = len(b.vt.Scrollback().Lines())
		}
	}

	// Normalize terminal-relative points against the same screen version.
	// The server lock spans this entire call, including formatting.
	point := func(key string, fallback captureCell) (captureCell, error) {
		value := area[key]
		if value == nil {
			return fallback, nil
		}
		if raw, ok := value.(string); ok && raw == "cursor" {
			return captureCell{cx, history + cy}, nil
		}
		v, ok := value.(M)
		if !ok {
			return captureCell{}, badRequest(key + ": expected a point or cursor")
		}
		tag := str(v, "tag")
		offset, height := 0, history+b.Rows
		switch tag {
		case "active":
			offset, height = history, b.Rows
		case "screen":
		case "history":
			height = history
		default:
			return captureCell{}, badRequest(key + ": expected active, screen, or history")
		}
		for _, name := range []string{"x", "y"} {
			if raw, ok := v[name]; ok {
				n, valid := raw.(float64)
				if !valid || n < 0 || n != float64(int(n)) {
					return captureCell{}, badRequest(key + ": invalid " + name)
				}
			}
		}
		x, y := int(num(v, "x", 0)), int(num(v, "y", 0))
		if x >= b.Cols || y >= height {
			return captureCell{}, badRequest(fmt.Sprintf("%s: position %s %d,%d is outside the terminal", key, tag, x, y))
		}
		return captureCell{x, y + offset}, nil
	}
	start := captureCell{}
	if flag(a, "active", false) {
		start.y = history
	}
	var err error
	if opts.start, err = point("from", start); err != nil {
		return nil, err
	}
	if opts.end, err = point("to", captureCell{b.Cols - 1, history + b.Rows - 1}); err != nil {
		return nil, err
	}
	opts.selected = area["from"] != nil || area["to"] != nil || flag(a, "active", false)
	opts.rect = flag(area, "rectangle", false)
	opts.trim = flag(a, "trim", false)
	opts.unwrap = flag(a, "unwrap", false)
	text, ok := b.ghost.captureArea(opts)
	if !ok {
		if native {
			return nil, badRequest("could not format this area")
		}
		text = b.portableSelection(opts)
		if opts.trim {
			text = strings.TrimRight(text, " \t\r\n")
		}
		if opts.mode == 1 && flag(a, "extra_kitty_keyboard", false) {
			text += b.ghost.fallbackKeyboard()
		}
	}
	// Ghostty distinguishes printed spaces from untouched cells. A second
	// trim here would drop rows and change the byte offsets for blob_read.
	result, err := b.capture(text, a)
	if err != nil {
		return nil, badRequest(err.Error())
	}
	return result, nil
}

func (b *Block) portableSelection(opts captureOptions) string {
	text := b.format(opts.mode == 1, b.vt.IsAltScreen())
	if opts.selected {
		start, end := opts.start, opts.end
		if start.y > end.y || start.y == end.y && start.x > end.x {
			start, end = end, start
		}
		lines := strings.Split(text, "\n")
		var out []string
		for y := start.y; y <= end.y && y < len(lines); y++ {
			x0, x1 := 0, b.Cols
			if opts.rect {
				x0, x1 = min(start.x, end.x), max(start.x, end.x)+1
			} else {
				if y == start.y {
					x0 = start.x
				}
				if y == end.y {
					x1 = end.x + 1
				}
			}
			out = append(out, ansi.Cut(lines[y], x0, x1))
		}
		text = strings.Join(out, "\n")
	}
	if opts.mode == 2 {
		return "<pre>" + html.EscapeString(text) + "</pre>"
	}
	return text
}
