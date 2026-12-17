//go:build !ghostty || !cgo

package main

import "github.com/charmbracelet/x/ansi"

const supportsTerminalReplies = false

// The standalone, pure Go build runs without a platform-specific VT archive.
type ghostScreen struct {
	afterCSI                   []byte
	modes, saved               map[ansi.Mode]bool
	mouseTracking, mouseFormat int
	mouse                      portableMouse
	mainKeys, altKeys          keyboardStack
	alternate, modifyOtherKeys bool
	cursorStyle                int
	cursorColor                string
	viewportRow                int // one-based, zero follows output
}

func replaySnapshot([]byte, terminalSizeRequest) []byte         { return nil }
func replayAtResize([]byte, []byte, terminalSizeRequest) []byte { return nil }
func decodeReplay([]byte, []byte, terminalSizeRequest, bool, ...replayResize) ([]byte, bool) {
	return nil, false
}

func (b *Block) alternateScreen() bool { return b.vt.IsAltScreen() }

func (g *ghostScreen) needsCursorReplay() bool { return false }
func (g *ghostScreen) theme(t *terminalTheme)  {}
func newScreen(cols, rows int) *ghostScreen {
	g := new(ghostScreen)
	g.resetModes()
	return g
}
func (g *ghostScreen) write(data []byte)                         {}
func (g *ghostScreen) atGround() bool                            { return true }
func (g *ghostScreen) writeUntilGround([]byte) (int, bool)       { return 0, true }
func (g *ghostScreen) handlesReplies() bool                      { return false }
func (b *Block) flushReplies()                                   {}
func (g *ghostScreen) resizeCells(cols, rows, width, height int) {}
func (g *ghostScreen) resize(cols, rows int)                     {}
func (g *ghostScreen) free()                                     {}
func (g *ghostScreen) render(mode int) []byte                    { return nil }
func (g *ghostScreen) replay() []byte                            { return nil }
func (*ghostScreen) capturePosition() (int, int, int, bool)      { return 0, 0, 0, false }
func (*ghostScreen) captureArea(captureOptions) (string, bool)   { return "", false }

func (b *Block) followOutput() { b.ghost.viewportRow = 0 }

func (b *Block) viewportTop() int {
	if b.vt.IsAltScreen() {
		return 0
	}
	bottom := b.vt.Scrollback().Len()
	if row := b.ghost.viewportRow; row > 0 && row-1 < bottom {
		return row - 1
	}
	b.followOutput()
	return bottom
}

func (b *Block) scrollViewport(rows int) {
	if b.vt.IsAltScreen() {
		return
	}
	row := max(0, b.viewportTop()+rows)
	if row >= b.vt.Scrollback().Len() {
		b.followOutput()
	} else {
		b.ghost.viewportRow = row + 1
	}
}

func (b *Block) mouseLink(at captureCell) string {
	_, link := b.portableCell(at.x, at.y)
	return link
}
