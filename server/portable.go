//go:build !ghostty || !cgo

package main

// The standalone, pure Go build runs without a platform-specific VT archive.
type ghostScreen struct{ bracketed, cursor bool }

func replaySnapshot([]byte, terminalSizeRequest) []byte { return nil }

func (g *ghostScreen) fallbackMode(n int, set bool) {
	if g != nil {
		switch n {
		case 1:
			g.cursor = set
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
		case 2004:
			return g.bracketed, true
		}
	}
	return false, false
}
func (g *ghostScreen) theme(t *terminalTheme)                  {}
func newScreen(cols, rows int) *ghostScreen                    { return &ghostScreen{} }
func (g *ghostScreen) write(data []byte)                       {}
func (g *ghostScreen) resize(cols, rows int)                   {}
func (g *ghostScreen) free()                                   {}
func (g *ghostScreen) render(mode int) []byte                  { return nil }
func (*ghostScreen) capturePosition() (int, int, int, bool)    { return 0, 0, 0, false }
func (*ghostScreen) captureArea(captureOptions) (string, bool) { return "", false }
