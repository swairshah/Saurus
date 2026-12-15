//go:build !ghostty || !cgo

package main

// The standalone, pure Go build runs without a platform-specific VT archive.
type ghostScreen struct{}

func (g *ghostScreen) mode(n int) (bool, bool) { return false, false }
func (g *ghostScreen) theme(t *terminalTheme)  {}
func newScreen(cols, rows int) *ghostScreen    { return &ghostScreen{} }
func (g *ghostScreen) write(data []byte)       {}
func (g *ghostScreen) resize(cols, rows int)   {}
func (g *ghostScreen) free()                   {}
func (g *ghostScreen) render(mode int) []byte  { return nil }
