//go:build !ghostty || !cgo

package main

import (
	"strconv"
	"strings"

	"github.com/charmbracelet/x/ansi"
)

// The current entry counts towards libghostty's eight-entry stack. The shell
// and the alternate screen have separate stacks, even across repeated visits.
type keyboardStack struct {
	entries [8]uint8
	top     int
}

func (s *keyboardStack) flags() uint8 { return s.entries[s.top] }

func (s *keyboardStack) update(cmd byte, params ansi.Params) {
	if cmd == '<' {
		count, _, _ := params.Param(0, 1)
		if count > s.top {
			*s = keyboardStack{}
		} else {
			s.top -= count
		}
		return
	}
	flags, _, _ := params.Param(0, 0)
	if flags > ansi.KittyAllFlags {
		return
	}
	if cmd == '>' {
		if s.top == len(s.entries)-1 {
			copy(s.entries[:], s.entries[1:])
		} else {
			s.top++
		}
		s.entries[s.top] = uint8(flags)
		return
	}
	mode, _, _ := params.Param(1, 1)
	switch mode {
	case 1:
		s.entries[s.top] = uint8(flags)
	case 2:
		s.entries[s.top] |= uint8(flags)
	case 3:
		s.entries[s.top] &^= uint8(flags)
	}
}

func (s *keyboardStack) setting() string {
	if s.flags() == 0 {
		return ""
	}
	return ansi.KittyKeyboard(int(s.flags()), 1)
}

// Restore every push, including a temporary zero, so a later pop works
// the same for a freshly attached viewer as for the original one.
func (s *keyboardStack) replay() string {
	var out strings.Builder
	if s.entries[0] != 0 {
		out.WriteString(ansi.KittyKeyboard(int(s.entries[0]), 1))
	}
	for _, v := range s.entries[1 : s.top+1] {
		out.WriteString(ansi.PushKittyKeyboard(int(v)))
	}
	return out.String()
}

func (g *ghostScreen) keyboard() *keyboardStack {
	if g.alternate {
		return &g.altKeys
	}
	return &g.mainKeys
}

func (b *Block) trackKeyboard() {
	// XTerm's modifyOtherKeys setting spans both screens and takes
	// effect again when a program pops its last Kitty keyboard mode.
	b.vt.RegisterCsiHandler(ansi.Command('>', 0, 'm'), func(params ansi.Params) bool {
		resource, _, _ := params.Param(0, 0)
		switch resource {
		case 0, 1, 2:
			b.ghost.modifyOtherKeys = false
		case 4:
			level, _, _ := params.Param(1, 0)
			b.ghost.modifyOtherKeys = level == 2
		}
		return true
	})
	b.vt.RegisterCsiHandler(ansi.Command('>', 0, 'n'), func(ansi.Params) bool {
		b.ghost.modifyOtherKeys = false
		return true
	})
	for _, cmd := range []byte{'=', '>', '<', '?'} {
		b.vt.RegisterCsiHandler(ansi.Command(cmd, 0, 'u'), func(params ansi.Params) bool {
			keys := b.ghost.keyboard()
			if cmd == '?' {
				if b.responders.Load() == 0 {
					b.writeReply([]byte("\x1b[?" + strconv.Itoa(int(keys.flags())) + "u"))
				}
			} else {
				keys.update(cmd, params)
			}
			return true
		})
	}
}

func (g *ghostScreen) fallbackKeyboard() string { return g.keyboard().setting() }

func (g *ghostScreen) fallbackScreen(alternate bool) string {
	start := g.mainKeys.replay()
	if g.modifyOtherKeys {
		start = "\x1b[>4;2m" + start
	}
	alt := g.altKeys.replay()
	if alternate {
		return start + "\x1b[?1049h" + alt
	}
	if alt != "" {
		return start + "\x1b[?1049h" + alt + "\x1b[?1049l"
	}
	return start
}
