package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"strings"
)

// Desktop clients have independent scroll positions. Address cells relative
// to the live screen (negative rows refer to history), without changing the
// shared server viewport or sending mouse input into the running application.
func (d *Server) desktopSelection(peer *Peer, p M) {
	id := str(p, "block_id")
	b := peer.watch[id]
	if !peer.gui || b == nil || d.blocks[id] != b || b.held || b.closed ||
		b.Creator != terminal || b.Session != str(p, "session_id") {
		return
	}
	b.reportDesktopSelection(p, d.terminalEvents(b))
}

func (b *Block) reportDesktopSelection(p M, emit func(string, M)) {
	alternate, ok := p["alternate"].(bool)
	if !ok || alternate != b.alternateScreen() || num(p, "columns", 0) != float64(b.Cols) ||
		num(p, "rows", 0) != float64(b.Rows) {
		return
	}
	digest, err := base64.StdEncoding.DecodeString(str(p, "sha256"))
	if err != nil || len(digest) != sha256.Size {
		return
	}
	history, _, _, native := b.ghost.capturePosition()
	if !native && !alternate {
		history = b.vt.Scrollback().Len()
	}
	point := func(name string) (captureCell, bool) {
		m := obj(p, name)
		x, xok := m["x"].(float64)
		y, yok := m["y"].(float64)
		if !xok || !yok || x < 0 || x >= float64(b.Cols) || y < -float64(history) ||
			y >= float64(b.Rows) || x != float64(int(x)) || y != float64(int(y)) {
			return captureCell{}, false
		}
		return captureCell{int(x), history + int(y)}, true
	}
	from, ok := point("from")
	if !ok {
		return
	}

	// A resize, reflow or new output can change what those coordinates mean
	// before the request arrives. Only publish text verified on both grids.
	matches := func(text string) bool {
		sum := sha256.Sum256([]byte(text))
		return text != "" && bytes.Equal(sum[:], digest)
	}
	switch str(p, "kind") {
	case "link":
		// Link hover can disappear on mouse-down. Verify the visible row and
		// obtain the OSC 8 target exclusively from the server's terminal.
		if url := b.mouseLink(from); url != "" {
			row := captureOptions{selected: true, start: captureCell{0, from.y},
				end: captureCell{b.Cols - 1, from.y}, trim: true, unwrap: true}
			if matches(b.selectionText(row)) {
				emit("url_clicked", M{"url": url})
			}
		}
	case "selection":
		to, valid := point("to")
		rectangle, ok := p["rectangle"].(bool)
		if !valid || !ok || to.y < from.y || (rectangle || from.y == to.y) && to.x < from.x {
			return
		}
		o := captureOptions{selected: true, start: from, end: to, trim: true, unwrap: true, rect: rectangle}
		text := b.selectionText(o)
		if matches(text) {
			emit("selection_copied", b.selectionPayload(text))
		}
	}
}

func (b *Block) selectionText(o captureOptions) string {
	text, ok := b.ghost.captureArea(o)
	if !ok {
		if _, _, _, native := b.ghost.capturePosition(); native {
			return ""
		}
		text = b.portableMouseText(o)
	}
	return strings.TrimRight(text, " \t\r\n")
}
