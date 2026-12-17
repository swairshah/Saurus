//go:build !ghostty || !cgo

package main

import (
	"maps"
	"regexp"
	"strings"

	"github.com/charmbracelet/x/ansi"
)

func (g *ghostScreen) resetModes() {
	g.mainKeys, g.altKeys, g.alternate = keyboardStack{}, keyboardStack{}, false
	g.cursorStyle, g.cursorColor = 0, ""
	g.modifyOtherKeys = false
	g.modes = make(map[ansi.Mode]bool, len(terminalModes))
	g.afterCSI = nil
	for _, m := range terminalModes {
		g.modes[m.id] = m.initial
	}
	g.saved = maps.Clone(g.modes)
	g.mouseTracking, g.mouseFormat, g.mouse = 0, 0, portableMouse{}
}

func (g *ghostScreen) modeValue(id ansi.Mode) (bool, bool) {
	v, ok := g.modes[id]
	return v, ok
}

func (g *ghostScreen) setMode(id ansi.Mode, set bool) {
	if _, known := g.modes[id]; !known {
		return
	}
	// Setting one mouse mode doesn't clear the other flags. Reports
	// use the most recent command, including a reset of an older flag.
	switch id {
	case ansi.DECMode(47), ansi.DECMode(1047), ansi.DECMode(1049):
		g.alternate = set
	case ansi.DECMode(3):
		set = set && g.modes[ansi.DECMode(40)]
	case ansi.DECMode(9), ansi.DECMode(1000), ansi.DECMode(1002), ansi.DECMode(1003):
		g.mouseTracking = 0
		if set {
			g.mouseTracking = id.Mode()
		}
	case ansi.DECMode(1005), ansi.DECMode(1006), ansi.DECMode(1015), ansi.DECMode(1016):
		g.mouseFormat = 0
		if set {
			g.mouseFormat = id.Mode()
		}
	}
	g.modes[id] = set
}

// The portable emulator lacks DECSTR and DEC private mode restore.
// Feed their effects back through its regular mode handlers after the
// parser returns to ground, before writing any subsequent screen content.
// These internal sequences never go to the PTY or to attached clients.
func (b *Block) writeEmulator(data []byte) {
	start := 0
	for i, c := range data {
		if c != 'p' && c != 'r' {
			continue
		}
		// A preceding printable letter already ended any CSI sequence.
		if i > start && data[i-1] >= '@' {
			continue
		}
		_, _ = b.vt.Write(data[start : i+1])
		start = i + 1
		if g := b.ghost; len(g.afterCSI) != 0 {
			_, _ = b.vt.Write(g.afterCSI)
			g.afterCSI = g.afterCSI[:0]
		}
	}
	if start < len(data) {
		_, _ = b.vt.Write(data[start:])
	}
}

func (g *ghostScreen) restoreMode(id ansi.Mode, set bool) {
	if set {
		g.afterCSI = append(g.afterCSI, ansi.SetMode(id)...)
	} else {
		g.afterCSI = append(g.afterCSI, ansi.ResetMode(id)...)
	}
}

// Observe parsed commands, so split sequences and control strings are
// handled by the same parser as the portable screen. Returning false lets
// the emulator apply its normal screen and cursor effects.
func (b *Block) trackModes() {
	g := b.ghost
	b.trackKeyboard()
	for _, code := range []int{10, 11, 12} {
		b.vt.RegisterOscHandler(code, func(data []byte) bool {
			// Keep the original precision for the viewer's color parser.
			if len(data) <= 256 {
				parts := strings.Split(string(data), ";")
				if index := 13 - code; index < len(parts) && cursorColorSpec.MatchString(parts[index]) {
					g.cursorColor = parts[index]
				}
			}
			return false
		})
	}
	b.vt.RegisterOscHandler(112, func([]byte) bool { g.cursorColor = ""; return false })
	for _, cmd := range []byte{'h', 'l'} {
		b.vt.RegisterCsiHandler(int(cmd), func(params ansi.Params) bool {
			for _, p := range params {
				g.setMode(ansi.ANSIMode(p.Param(-1)), cmd == 'h')
			}
			return false
		})
		b.vt.RegisterCsiHandler(ansi.Command('?', 0, cmd), func(params ansi.Params) bool {
			for i, p := range params {
				n := p.Param(-1)
				g.setMode(ansi.DECMode(n), cmd == 'h')
				if n == 47 {
					// The Go emulator only recognizes the newer alias.
					params[i] = 1047
				}
			}
			return false
		})
	}
	for _, cmd := range []byte{'=', '>'} {
		b.vt.RegisterEscHandler(int(cmd), func() bool {
			g.setMode(ansi.DECMode(66), cmd == '=')
			return false
		})
	}
	b.vt.RegisterCsiHandler(ansi.Command(0, ' ', 'q'), func(params ansi.Params) bool {
		style, _, _ := params.Param(0, 0)
		if style >= 0 && style <= 6 {
			g.cursorStyle = style
			g.setMode(ansi.DECMode(12), style%2 != 0)
		}
		return false
	})
	b.vt.RegisterEscHandler('c', func() bool {
		g.resetModes()
		return false
	})
	b.vt.RegisterCsiHandler(ansi.Command(0, '!', 'p'), func(ansi.Params) bool {
		// DECSTR resets a subset of modes and the cursor style.
		g.cursorStyle = 0
		g.modifyOtherKeys = false
		for _, m := range terminalModes {
			switch m.id {
			case ansi.ANSIMode(2), ansi.ANSIMode(4), ansi.DECMode(1), ansi.DECMode(6),
				ansi.DECMode(7), ansi.DECMode(12), ansi.DECMode(25), ansi.DECMode(45),
				ansi.DECMode(66), ansi.DECMode(69), ansi.DECMode(1045):
				g.restoreMode(m.id, m.initial)
			}
		}
		return false
	})
	b.vt.RegisterCsiHandler(ansi.Command('?', 0, 's'), func(params ansi.Params) bool {
		for _, p := range params {
			id := ansi.DECMode(p.Param(-1))
			if value, ok := g.modeValue(id); ok {
				g.saved[id] = value
			}
		}
		return false
	})
	b.vt.RegisterCsiHandler(ansi.Command('?', 0, 'r'), func(params ansi.Params) bool {
		for _, p := range params {
			id := ansi.DECMode(p.Param(-1))
			if v, ok := g.saved[id]; ok {
				g.restoreMode(id, v)
			}
		}
		return false
	})
}

// Never reflect control bytes or queries when rebuilding OSC 12.
var cursorColorSpec = regexp.MustCompile(`^(?:#(?:[a-fA-F0-9]{3}){1,4}|(?:[a-fA-F0-9]{3}){1,2}|rgb:[a-fA-F0-9]{1,4}(?:/[a-fA-F0-9]{1,4}){2}|rgbi:[0-9.]+(?:/[0-9.]+){2}|[a-zA-Z][a-zA-Z0-9 ]{0,47})$`)

func (g *ghostScreen) fallbackCursor() string {
	s := g.replayCursorShape()
	if g.cursorColor != "" {
		s += "\x1b]12;" + g.cursorColor + "\x1b\\"
	}
	return s
}
