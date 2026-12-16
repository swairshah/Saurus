//go:build !ghostty || !cgo

package main

// The standalone, pure Go build runs without a platform-specific VT archive.
type ghostScreen struct {
	bracketed, cursor, focusEvents bool
	mouseTracking, mouseFormat     int
	mouse                          portableMouse
	viewportRow                    int // one-based, zero follows output
}

func replaySnapshot([]byte, terminalSizeRequest) []byte         { return nil }
func replayAtResize([]byte, []byte, terminalSizeRequest) []byte { return nil }
func decodeReplay([]byte, []byte, terminalSizeRequest, bool, ...replayResize) ([]byte, bool) {
	return nil, false
}

func (b *Block) alternateScreen() bool { return b.vt.IsAltScreen() }

func (g *ghostScreen) fallbackMode(n int, set bool) {
	if g != nil {
		switch n {
		case 1:
			g.cursor = set
		case 1004:
			g.focusEvents = set
		case 9, 1000, 1002, 1003:
			if set {
				g.mouseTracking = n
			} else if g.mouseTracking == n {
				g.mouseTracking = 0
			}
		case 1005, 1006, 1015, 1016:
			if set {
				g.mouseFormat = n
			} else if g.mouseFormat == n {
				g.mouseFormat = 0
			}
		case 2004:
			g.bracketed = set
		}
	}
}
func (g *ghostScreen) mode(n int) (bool, bool) {
	if g != nil {
		switch n {
		case 1:
			return g.cursor, true
		case 1004:
			return g.focusEvents, true
		case 9, 1000, 1002, 1003:
			return g.mouseTracking == n, true
		case 1005, 1006, 1015, 1016:
			return g.mouseFormat == n, true
		case 2004:
			return g.bracketed, true
		}
	}
	return false, false
}
func (g *ghostScreen) theme(t *terminalTheme)                  {}
func newScreen(cols, rows int) *ghostScreen                    { return &ghostScreen{} }
func (g *ghostScreen) write(data []byte)                       {}
func (g *ghostScreen) atGround() bool                          { return true }
func (g *ghostScreen) writeUntilGround([]byte) (int, bool)     { return 0, true }
func (g *ghostScreen) resize(cols, rows int)                   {}
func (g *ghostScreen) free()                                   {}
func (g *ghostScreen) render(mode int) []byte                  { return nil }
func (g *ghostScreen) replay() []byte                          { return nil }
func (*ghostScreen) capturePosition() (int, int, int, bool)    { return 0, 0, 0, false }
func (*ghostScreen) captureArea(captureOptions) (string, bool) { return "", false }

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
