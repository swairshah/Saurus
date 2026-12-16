package main

import (
	"strings"
	"time"
)

// Keep gestures per connection. A second viewer must not be able to finish
// another client's drag, or inherit its double-click count.
type mouseSelection struct {
	screen          *ghostScreen
	program         uint64
	start           captureCell
	cols, rows      int
	alternate, held bool
	clicks          int
	when            time.Time
}

func (p *mouseSelection) sameScreen(b *Block) bool {
	return p.screen == b.ghost && p.program == b.processGeneration && p.alternate == b.alternateScreen()
}

func (p *mouseSelection) handle(b *Block, at captureCell, release bool, emit func(string, M)) {
	sameGrid := p.sameScreen(b) && p.cols == b.Cols && p.rows == b.Rows
	if !release {
		if at.x < 0 || at.y < 0 || at.x >= b.Cols || at.y >= b.Rows {
			*p = mouseSelection{}
			return
		}
		clicks := 1
		now := time.Now()
		if sameGrid && p.start == at && now.Sub(p.when) <= 450*time.Millisecond {
			clicks = min(3, p.clicks+1)
		}
		*p = mouseSelection{screen: b.ghost, program: b.processGeneration, start: at, cols: b.Cols, rows: b.Rows,
			alternate: b.alternateScreen(), held: true, clicks: clicks, when: now}
		return
	}
	if !p.held || !sameGrid {
		*p = mouseSelection{}
		return
	}
	p.held = false
	at.x = min(max(at.x, 0), b.Cols-1)
	at.y = min(max(at.y, 0), b.Rows-1)
	if p.start == at && p.clicks == 1 {
		if url := b.mouseLink(at); url != "" {
			emit("url_clicked", M{"url": url})
		}
		return
	}
	start, end := p.start, at
	if end.y < start.y || end.y == start.y && end.x < start.x {
		start, end = end, start
		// A backwards cell drag stops just before the original press.
		if p.clicks == 1 {
			end.x--
			if end.x < 0 {
				end.x, end.y = b.Cols-1, end.y-1
			}
		}
	}
	opts := captureOptions{selected: true, start: start, end: end, clicks: p.clicks, trim: true, unwrap: true}
	history, _, _, native := b.ghost.capturePosition()
	var text string
	if native {
		opts.start.y += history
		opts.end.y += history
		text, _ = b.ghost.captureArea(opts)
	} else {
		text = b.portableMouseText(opts)
	}
	if text = strings.TrimRight(text, " \t\r\n"); text != "" {
		emit("selection_copied", b.selectionPayload(text))
	}
}

// The event budget includes JSON escaping, unlike the raw byte count. A
// selection shares the format/blob_read ring, never the OSC 52 clipboard.
func (b *Block) selectionPayload(text string) M {
	m := M{"bytes": len(text), "text": text}
	if len(text) > 48<<10 || len(encoded(m)) > 48<<10 {
		delete(m, "text")
		m["id"] = b.storeBlob(text)
	}
	return m
}

// The portable emulator exposes cells but has no word or line selection API.
func (b *Block) portableMouseText(o captureOptions) string {
	space := func(x, y int) bool {
		c := b.vt.CellAt(x, y)
		return c == nil || strings.TrimSpace(c.Content) == ""
	}
	switch o.clicks {
	case 2:
		for o.start.x > 0 && space(o.start.x-1, o.start.y) == space(o.start.x, o.start.y) {
			o.start.x--
		}
		for o.end.x+1 < b.Cols && space(o.end.x+1, o.end.y) == space(o.end.x, o.end.y) {
			o.end.x++
		}
	case 3:
		o.start.x, o.end.x = 0, b.Cols-1
	}
	var out strings.Builder
	for y := o.start.y; y <= o.end.y; y++ {
		from, to := 0, b.Cols-1
		if y == o.start.y {
			from = o.start.x
		}
		if y == o.end.y {
			to = o.end.x
		}
		var row strings.Builder
		for x := from; x <= to; x++ {
			if c := b.vt.CellAt(x, y); c != nil {
				row.WriteString(c.Content)
			} else {
				row.WriteByte(' ')
			}
		}
		if y > o.start.y {
			out.WriteByte('\n')
		}
		out.WriteString(strings.TrimRight(row.String(), " "))
	}
	return out.String()
}
