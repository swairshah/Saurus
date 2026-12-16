package main

import (
	"fmt"
	"math"

	"github.com/charmbracelet/x/ansi"
)

// Mouse events on the control socket use zero-based cells. The data stream
// already contains encoded bytes and does not go through this conversion.
var wireButtons = map[string]ansi.MouseButton{
	"left": ansi.MouseLeft, "middle": ansi.MouseMiddle, "right": ansi.MouseRight,
	"four": ansi.MouseButton4, "five": ansi.MouseButton5, "six": ansi.MouseButton6,
	"seven": ansi.MouseButton7, "eight": ansi.MouseButton8, "nine": ansi.MouseButton9,
	"ten": ansi.MouseButton10, "eleven": ansi.MouseButton11,
}

// A tracked wheel produces one press on the dominant axis per event.
// Equal deltas favor the vertical axis, even for fractional trackpad input.
func wheelButton(dx, dy float64) ansi.MouseButton {
	switch {
	case math.Abs(dx) > math.Abs(dy):
		if dx < 0 {
			return ansi.MouseButton6
		}
		return ansi.MouseButton7
	case dy < 0:
		return ansi.MouseButton4
	case dy > 0:
		return ansi.MouseButton5
	default:
		return ansi.MouseNone
	}
}

func (b *Block) pointerEvent(kind string, p M, pointer *mouseSelection, emit func(string, M)) error {
	for _, k := range []string{"x", "y"} {
		if p[k] != nil {
			v, ok := p[k].(float64)
			if !ok || v != float64(int(v)) {
				return badRequest("expected an integer mouse coordinate")
			}
		}
	}
	if _, ok := p["mods"].(string); p["mods"] != nil && !ok {
		return badRequest("expected mouse modifiers")
	}
	if _, ok := p["button"].(string); kind == "mouse" && p["button"] != nil && !ok {
		return badRequest("expected a mouse button name")
	}
	x, y := int(num(p, "x", 0)), int(num(p, "y", 0))
	action := "press"
	if kind == "mouse" {
		var err error
		action, err = inputAction(p, "press", "release", "motion")
		if err != nil || action == "" {
			return err
		}
	}
	mode := func(n int) bool { on, _ := b.ghost.mode(n); return on }
	anyMotion, drag, x10 := mode(1003), mode(1002), mode(9)
	tracking := anyMotion || drag || x10 || mode(1000)
	button := wireButtons[str(p, "button")]
	if kind == "wheel" {
		for _, key := range []string{"delta_x", "delta_y"} {
			if _, ok := p[key].(float64); p[key] != nil && !ok {
				return badRequest("expected a numeric wheel delta")
			}
		}
		dx, dy := num(p, "delta_x", 0), num(p, "delta_y", 0)
		if !tracking {
			// Deltas are pixels. Clamp before narrowing to an integer.
			rows := math.Round(dy / float64(max(1, b.cellHeight)))
			if rows != 0 {
				b.scrollViewport(int(max(-1<<30, min(1<<30, rows))))
			}
			return nil
		}
		button = wheelButton(dx, dy)
	}
	motion, release := action == "motion", action == "release"
	if !motion && (button == ansi.MouseNone || (!release && action != "press")) {
		return nil
	}
	mods := wireMods(str(p, "mods"))
	// A terminal application may change mouse modes while the button is
	// down. A selection that started outside the PTY stays outside it.
	selecting := pointer.held && pointer.screen == b.ghost
	if button == ansi.MouseLeft && !motion {
		if !release {
			// Rex continues a selection on this screen even when the app
			// subsequently enables mouse reporting. Don't carry it into a new job.
			selecting = !tracking || mods&shiftMod != 0 || pointer.sameScreen(b)
			if !selecting {
				*pointer = mouseSelection{}
			}
		}
		if selecting {
			pointer.handle(b, captureCell{x, y}, release, emit)
			return nil
		}
	}
	if !tracking || motion && selecting || x < 0 || y < 0 || x >= b.Cols || y >= b.Rows {
		return nil
	}
	if x10 && (release || motion || button > ansi.MouseRight) {
		return nil
	}
	cell := [2]int{x + 1, y + 1}
	pixels := mode(1016)
	if motion && ((!pixels && cell == b.lastMouseCell) || !anyMotion && (!drag || button == ansi.MouseNone)) {
		return nil
	}
	if x10 {
		mods = 0
	}
	sgr := pixels || mode(1006)
	if release && !sgr {
		button = ansi.MouseNone
	}
	code := ansi.EncodeMouseButton(button, motion, mods&shiftMod != 0, mods&altMod != 0, mods&ctrlMod != 0)
	var data []byte
	switch {
	case pixels:
		// Pixel reports point at the center of the cell.
		w, h := max(1, b.cellWidth), max(1, b.cellHeight)
		data = []byte(ansi.MouseSgr(code, x*w+(w-1)/2, y*h+(h-1)/2, release))
	case sgr:
		data = []byte(ansi.MouseSgr(code, x, y, release))
	case mode(1015):
		data = fmt.Appendf(nil, "\x1b[%d;%d;%dM", int(code)+32, x+1, y+1)
	case mode(1005):
		data = fmt.Appendf(nil, "\x1b[M%c%c%c", code+32, x+33, y+33)
	default:
		if x > 222 || y > 222 {
			return nil
		}
		data = []byte{27, '[', 'M', code + 32, byte(x + 33), byte(y + 33)}
	}
	if err := b.write(data); err != nil {
		return err
	}
	b.lastMouseCell = cell
	return nil
}
