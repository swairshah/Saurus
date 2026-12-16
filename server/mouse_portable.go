//go:build !ghostty || !cgo

package main

import (
	"fmt"
	"math"

	"github.com/charmbracelet/x/ansi"
)

type portableMouse struct {
	tracking, format, cols, rows, width, height int
	x, y                                        int
}

func (g *ghostScreen) tracksMouse() bool { return g.mouseTracking != 0 }

func (b *Block) encodePointer(action string, button ansi.MouseButton, mods, x, y int) ([]byte, error) {
	g := b.ghost
	motion, release := action == "motion", action == "release"
	if !release && (x < 0 || x >= b.Cols || y < 0 || y >= b.Rows) {
		return nil, nil
	}
	switch g.mouseTracking {
	case 9:
		if motion || release || button < ansi.MouseLeft || button > ansi.MouseRight {
			return nil, nil
		}
		mods = 0
	case 1000:
		if motion {
			return nil, nil
		}
	case 1002:
		if motion && button == ansi.MouseNone {
			return nil, nil
		}
	case 1003:
	default:
		return nil, nil
	}
	// Releases use the nearest valid cell except in SGR pixel mode,
	// which retains the actual signed position outside the viewport.
	cx, cy := min(max(x, 0), b.Cols-1), min(max(y, 0), b.Rows-1)
	next := portableMouse{g.mouseTracking, g.mouseFormat, b.Cols, b.Rows, b.cellWidth, b.cellHeight, cx, cy}
	if motion && g.mouseFormat != 1016 && next == g.mouse {
		return nil, nil
	}
	g.mouse = next
	if release && g.mouseFormat != 1006 && g.mouseFormat != 1016 {
		button = ansi.MouseNone
	} else if (!motion && button == ansi.MouseNone) || button > ansi.MouseButton9 {
		return nil, nil
	}
	code := ansi.EncodeMouseButton(button, motion, mods&shiftMod != 0, mods&altMod != 0, mods&ctrlMod != 0)
	switch g.mouseFormat {
	case 1016:
		// Unlike cell reports, pixel reports have no one-based offset.
		px, py := int(math.Round(mousePixel(x, b.cellWidth))), int(math.Round(mousePixel(y, b.cellHeight)))
		end := 'M'
		if release {
			end = 'm'
		}
		return fmt.Appendf(nil, "\x1b[<%d;%d;%d%c", code, px, py, end), nil
	case 1006:
		return []byte(ansi.MouseSgr(code, cx, cy, release)), nil
	case 1015:
		return fmt.Appendf(nil, "\x1b[%d;%d;%dM", int(code)+32, cx+1, cy+1), nil
	case 1005:
		return fmt.Appendf(nil, "\x1b[M%c%c%c", code+32, cx+33, cy+33), nil
	default:
		if cx > 222 || cy > 222 {
			return nil, nil
		}
		return []byte{27, '[', 'M', code + 32, byte(cx + 33), byte(cy + 33)}, nil
	}
}
