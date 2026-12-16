//go:build ghostty && cgo

package main

/*
#include <ghostty/vt.h>

static bool tracks_mouse(GhosttyTerminal term) {
    bool tracking = false;
    return term && ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING,
        &tracking) == GHOSTTY_SUCCESS && tracking;
}

static int encode_mouse(GhosttyTerminal term, GhosttyMouseEncoder enc, GhosttyMouseEvent ev,
        GhosttyMouseAction action, GhosttyMouseButton button, GhosttyMods mods,
        float x, float y, uint32_t cols, uint32_t rows, uint32_t w, uint32_t h,
        uint8_t *data, size_t capacity) {
    GhosttyMouseEncoderSize size = GHOSTTY_INIT_SIZED(GhosttyMouseEncoderSize);
    size.screen_width = cols * w;
    size.screen_height = rows * h;
    size.cell_width = w;
    size.cell_height = h;
    if (ghostty_mouse_encoder_set_from_terminal(enc, term) != GHOSTTY_SUCCESS ||
        ghostty_mouse_encoder_set(enc, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size) != GHOSTTY_SUCCESS ||
        ghostty_mouse_event_set_position(ev, (GhosttyMousePosition){x,y}) != GHOSTTY_SUCCESS ||
        ghostty_mouse_event_set_action(ev, action) != GHOSTTY_SUCCESS ||
        ghostty_mouse_event_set_mods(ev, mods) != GHOSTTY_SUCCESS) return -1;
    GhosttyResult result = action == GHOSTTY_MOUSE_ACTION_MOTION && button == GHOSTTY_MOUSE_BUTTON_UNKNOWN
        ? ghostty_mouse_event_clear_button(ev) : ghostty_mouse_event_set_button(ev, button);
    if (result != GHOSTTY_SUCCESS) return -1;
    size_t written = 0;
    if (ghostty_mouse_encoder_encode(enc, ev, data, capacity, &written) != GHOSTTY_SUCCESS) return -1;
    return (int)written;
}
*/
import "C"

import (
	"errors"
	"unsafe"

	"github.com/charmbracelet/x/ansi"
)

// Motion filtering belongs to the PTY. All clients reporting the same
// cell share the encoder, which resets its position when modes or size change.
type nativeMouse struct {
	encoder C.GhosttyMouseEncoder
	event   C.GhosttyMouseEvent
}

func (m *nativeMouse) free() {
	if m.encoder != nil {
		C.ghostty_mouse_encoder_free(m.encoder)
		m.encoder = nil
	}
	if m.event != nil {
		C.ghostty_mouse_event_free(m.event)
		m.event = nil
	}
}

func (g *ghostScreen) tracksMouse() bool { return bool(C.tracks_mouse(g.ptr)) }

func (b *Block) encodePointer(action string, button ansi.MouseButton, mods, x, y int) ([]byte, error) {
	m := &b.ghost.mouse
	if m.encoder == nil {
		on := C.bool(true)
		if C.ghostty_mouse_encoder_new(nil, &m.encoder) != C.GHOSTTY_SUCCESS ||
			C.ghostty_mouse_event_new(nil, &m.event) != C.GHOSTTY_SUCCESS ||
			C.ghostty_mouse_encoder_set(m.encoder, C.GHOSTTY_MOUSE_ENCODER_OPT_TRACK_LAST_CELL, unsafe.Pointer(&on)) != C.GHOSTTY_SUCCESS {
			m.free()
			return nil, errors.New("could not initialize mouse encoder")
		}
	}
	a := C.GhosttyMouseAction(C.GHOSTTY_MOUSE_ACTION_PRESS)
	switch action {
	case "motion":
		a = C.GHOSTTY_MOUSE_ACTION_MOTION
	case "release":
		a = C.GHOSTTY_MOUSE_ACTION_RELEASE
	}
	// ANSI numbers the middle button second. Ghostty numbers it third.
	key := C.GhosttyMouseButton(button)
	switch button {
	case ansi.MouseRight:
		key = C.GHOSTTY_MOUSE_BUTTON_RIGHT
	case ansi.MouseMiddle:
		key = C.GHOSTTY_MOUSE_BUTTON_MIDDLE
	}
	w, h := max(1, b.cellWidth), max(1, b.cellHeight)
	var buf [64]byte
	n := C.encode_mouse(b.ghost.ptr, m.encoder, m.event, a, key, C.GhosttyMods(mods),
		C.float(mousePixel(x, w)), C.float(mousePixel(y, h)),
		C.uint32_t(b.Cols), C.uint32_t(b.Rows), C.uint32_t(w), C.uint32_t(h),
		(*C.uint8_t)(&buf[0]), C.size_t(len(buf)))
	if n < 0 {
		return nil, errors.New("could not encode mouse event")
	}
	return buf[:n], nil
}
