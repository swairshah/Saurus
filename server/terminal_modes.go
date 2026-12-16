package main

import "github.com/charmbracelet/x/ansi"

// The modes method lists ANSI modes before DEC private modes. The two
// namespaces share numbers (4 and 12) but have independent state.
var terminalModes = [...]struct {
	id      ansi.Mode
	name    string
	initial bool
}{
	{ansi.ANSIMode(2), "disable_keyboard", false},
	{ansi.ANSIMode(4), "insert", false},
	{ansi.ANSIMode(12), "send_receive_mode", true},
	{ansi.ANSIMode(20), "linefeed", false},
	{ansi.DECMode(1), "cursor_keys", false},
	{ansi.DECMode(3), "132_column", false},
	{ansi.DECMode(4), "slow_scroll", false},
	{ansi.DECMode(5), "reverse_colors", false},
	{ansi.DECMode(6), "origin", false},
	{ansi.DECMode(7), "wraparound", true},
	{ansi.DECMode(8), "autorepeat", false},
	{ansi.DECMode(9), "mouse_event_x10", false},
	{ansi.DECMode(12), "cursor_blinking", false},
	{ansi.DECMode(25), "cursor_visible", true},
	{ansi.DECMode(40), "enable_mode_3", false},
	{ansi.DECMode(45), "reverse_wrap", false},
	{ansi.DECMode(47), "alt_screen_legacy", false},
	{ansi.DECMode(66), "keypad_keys", false},
	{ansi.DECMode(67), "backarrow_key_mode", false},
	{ansi.DECMode(69), "enable_left_and_right_margin", false},
	{ansi.DECMode(1000), "mouse_event_normal", false},
	{ansi.DECMode(1002), "mouse_event_button", false},
	{ansi.DECMode(1003), "mouse_event_any", false},
	{ansi.DECMode(1004), "focus_event", false},
	{ansi.DECMode(1005), "mouse_format_utf8", false},
	{ansi.DECMode(1006), "mouse_format_sgr", false},
	{ansi.DECMode(1007), "mouse_alternate_scroll", true},
	{ansi.DECMode(1015), "mouse_format_urxvt", false},
	{ansi.DECMode(1016), "mouse_format_sgr_pixels", false},
	{ansi.DECMode(1035), "ignore_keypad_with_numlock", true},
	{ansi.DECMode(1036), "alt_esc_prefix", true},
	{ansi.DECMode(1039), "alt_sends_escape", false},
	{ansi.DECMode(1045), "reverse_wrap_extended", false},
	{ansi.DECMode(1047), "alt_screen", false},
	{ansi.DECMode(1048), "save_cursor", false},
	{ansi.DECMode(1049), "alt_screen_save_cursor_clear_enter", false},
	{ansi.DECMode(2004), "bracketed_paste", false},
	{ansi.DECMode(2026), "synchronized_output", false},
	{ansi.DECMode(2027), "grapheme_cluster", true},
	{ansi.DECMode(2031), "report_color_scheme", false},
	{ansi.DECMode(2033), "report_visibility", false},
	{ansi.DECMode(2048), "in_band_size_reports", false},
	{ansi.DECMode(5522), "kitty_paste_events", false},
	{ansi.DECMode(9001), "win32_input", false},
}

func (g *ghostScreen) mode(n int) (bool, bool) {
	return g.modeValue(ansi.DECMode(n))
}

// DECSET/DECRST 12 can override the blink bit after DECSCUSR selected
// the shape. Leave an unstyled cursor under the viewing client's control.
func (g *ghostScreen) replayCursorShape() string {
	blink, _ := g.mode(12)
	if g.cursorStyle == 0 {
		if blink {
			return "\x1b[?12h"
		}
		return ""
	}
	style := g.cursorStyle + g.cursorStyle%2
	if blink {
		style--
	}
	return string([]byte{'\x1b', '[', '0' + byte(style), ' ', 'q'})
}

func (b *Block) modes() M {
	screen := "primary"
	if b.alternateScreen() {
		screen = "alternate"
	}
	modes := make([]M, 0, len(terminalModes))
	for _, m := range terminalModes {
		v, ok := b.ghost.modeValue(m.id)
		if !ok {
			continue
		}
		item := M{"name": m.name, "number": m.id.Mode(), "set": v}
		if _, standard := m.id.(ansi.ANSIMode); standard {
			item["ansi"] = true
		}
		if m.initial {
			item["default"] = true
		}
		modes = append(modes, item)
	}
	return M{"screen": screen, "modes": modes}
}
