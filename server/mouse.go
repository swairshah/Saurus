package main

import (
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
	tracking := b.ghost.tracksMouse()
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
		if button == ansi.MouseNone {
			return nil
		}
	}
	release := action == "release"
	mods := wireMods(str(p, "mods"))
	// A selection consumes left button transitions. Motion tracking is
	// independent and can still be requested by the program during a drag.
	if button == ansi.MouseLeft && action != "motion" {
		selecting := pointer.held && pointer.screen == b.ghost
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
	if !tracking {
		return nil
	}
	// Terminal programs need a release even when the drag ended outside
	// the window. The active mouse format determines how to handle it.
	data, err := b.encodePointer(action, button, mods, x, y)
	if err != nil || len(data) == 0 {
		return err
	}
	return b.write(data)
}

// Convert a zero-based cell to its pixel center. Keep it in the range
// representable by the encoder's signed pixel coordinates.
func mousePixel(cell, size int) float64 {
	return max(-1<<30, min(1<<30, (float64(cell)+0.5)*float64(max(1, size))))
}
