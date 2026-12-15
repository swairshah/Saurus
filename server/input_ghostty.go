//go:build ghostty && cgo

package main

/*
#include <ghostty/vt.h>

// The encoder borrows the UTF-8 data only for the duration of this call.
static int encode_key(GhosttyTerminal t, GhosttyKey key, GhosttyMods mods,
                      uint32_t base, const uint8_t *text, size_t text_len,
                      int action, GhosttyMods consumed, bool composing,
                      uint8_t *out, size_t capacity, size_t *written) {
 GhosttyKeyEncoder encoder;
 GhosttyKeyEvent ev;
 if (!t || ghostty_key_encoder_new(NULL,&encoder)!=GHOSTTY_SUCCESS) return -1;
 if (ghostty_key_event_new(NULL,&ev)!=GHOSTTY_SUCCESS) {
   ghostty_key_encoder_free(encoder);
   return -1;
 }
 int rc=-1;
 if(ghostty_key_encoder_set_from_terminal(encoder,t)!=GHOSTTY_SUCCESS)goto end;
 GhosttyOptionAsAlt option=GHOSTTY_OPTION_AS_ALT_TRUE;
 // Option generated the text in the active input source. Present the
 // character without an additional Alt prefix or Kitty modifier.
 if (text_len && (consumed&GHOSTTY_MODS_ALT)) {
   mods &= ~(GHOSTTY_MODS_ALT|GHOSTTY_MODS_ALT_SIDE);
   consumed &= ~GHOSTTY_MODS_ALT;
 }
 ghostty_key_encoder_set(encoder,GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT,&option);
 ghostty_key_event_set_key(ev,key);
 ghostty_key_event_set_mods(ev,mods);
 ghostty_key_event_set_unshifted_codepoint(ev,base);
 if (text_len) {
   ghostty_key_event_set_utf8(ev,(GhosttyString){.ptr=text,.len=text_len});
 }
 ghostty_key_event_set_consumed_mods(ev,consumed);
 ghostty_key_event_set_composing(ev,composing);
 ghostty_key_event_set_action(ev,action<0 ? GHOSTTY_KEY_ACTION_PRESS : (GhosttyKeyAction) action);
 size_t pressed=0,released=0;
 if (ghostty_key_encoder_encode(encoder,ev,out,capacity,&pressed)!=GHOSTTY_SUCCESS)goto end;
 if (action<0) {
   ghostty_key_event_set_action(ev,GHOSTTY_KEY_ACTION_RELEASE);
   if (ghostty_key_encoder_encode(encoder,ev,out+pressed,capacity-pressed,&released)!=GHOSTTY_SUCCESS)goto end;
 }
 *written=pressed+released;
 rc=0;
end:
 ghostty_key_event_free(ev);
 ghostty_key_encoder_free(encoder);
 return rc;
}
*/
import "C"

import (
	"fmt"
	"strconv"
	"unsafe"
)

var ghostKeys = map[string]C.GhosttyKey{
	"enter": C.GHOSTTY_KEY_ENTER, "tab": C.GHOSTTY_KEY_TAB, "escape": C.GHOSTTY_KEY_ESCAPE, "space": C.GHOSTTY_KEY_SPACE,
	"backspace": C.GHOSTTY_KEY_BACKSPACE, "delete": C.GHOSTTY_KEY_DELETE, "insert": C.GHOSTTY_KEY_INSERT,
	"left": C.GHOSTTY_KEY_ARROW_LEFT, "right": C.GHOSTTY_KEY_ARROW_RIGHT, "up": C.GHOSTTY_KEY_ARROW_UP, "down": C.GHOSTTY_KEY_ARROW_DOWN,
	"home": C.GHOSTTY_KEY_HOME, "end": C.GHOSTTY_KEY_END, "pageup": C.GHOSTTY_KEY_PAGE_UP, "pagedown": C.GHOSTTY_KEY_PAGE_DOWN,
	"`": C.GHOSTTY_KEY_BACKQUOTE, "-": C.GHOSTTY_KEY_MINUS, "=": C.GHOSTTY_KEY_EQUAL, "[": C.GHOSTTY_KEY_BRACKET_LEFT, "]": C.GHOSTTY_KEY_BRACKET_RIGHT,
	"\\": C.GHOSTTY_KEY_BACKSLASH, ";": C.GHOSTTY_KEY_SEMICOLON, "'": C.GHOSTTY_KEY_QUOTE, ",": C.GHOSTTY_KEY_COMMA, ".": C.GHOSTTY_KEY_PERIOD, "/": C.GHOSTTY_KEY_SLASH,
}

func (g *ghostScreen) encodeKey(k inputKey) ([]byte, error) {
	key := ghostKeys[k.name]
	switch {
	case k.base >= 'a' && k.base <= 'z':
		key = C.GhosttyKey(C.GHOSTTY_KEY_A + k.base - 'a')
	case k.base >= '0' && k.base <= '9':
		key = C.GhosttyKey(C.GHOSTTY_KEY_DIGIT_0 + k.base - '0')
	case len(k.name) > 1 && k.name[0] == 'f':
		n, _ := strconv.Atoi(k.name[1:])
		key = C.GhosttyKey(C.GHOSTTY_KEY_F1 + n - 1)
	}
	if key == 0 || g == nil {
		return nil, fmt.Errorf("unavailable key %q", k.name)
	}
	text := k.text
	if k.mods&(ctrlMod|superMod) != 0 {
		text = ""
	}
	consumed := 0
	if text != "" {
		consumed = k.mods & shiftMod
	}
	return g.encodeEvent(key, k.mods, k.base, text, -1, consumed, false)
}

// Each client.key request represents exactly one event. The key position and
// unshifted codepoint can differ on non-US keyboard layouts. Never derive one
// from the other or synthesize a release here.
var wireKeys = func() map[string]C.GhosttyKey {
	keys := map[string]C.GhosttyKey{
		"unidentified":           C.GHOSTTY_KEY_UNIDENTIFIED,
		"backquote":              C.GHOSTTY_KEY_BACKQUOTE,
		"backslash":              C.GHOSTTY_KEY_BACKSLASH,
		"bracket_left":           C.GHOSTTY_KEY_BRACKET_LEFT,
		"bracket_right":          C.GHOSTTY_KEY_BRACKET_RIGHT,
		"comma":                  C.GHOSTTY_KEY_COMMA,
		"equal":                  C.GHOSTTY_KEY_EQUAL,
		"intl_backslash":         C.GHOSTTY_KEY_INTL_BACKSLASH,
		"intl_ro":                C.GHOSTTY_KEY_INTL_RO,
		"intl_yen":               C.GHOSTTY_KEY_INTL_YEN,
		"minus":                  C.GHOSTTY_KEY_MINUS,
		"period":                 C.GHOSTTY_KEY_PERIOD,
		"quote":                  C.GHOSTTY_KEY_QUOTE,
		"semicolon":              C.GHOSTTY_KEY_SEMICOLON,
		"slash":                  C.GHOSTTY_KEY_SLASH,
		"alt_left":               C.GHOSTTY_KEY_ALT_LEFT,
		"alt_right":              C.GHOSTTY_KEY_ALT_RIGHT,
		"backspace":              C.GHOSTTY_KEY_BACKSPACE,
		"caps_lock":              C.GHOSTTY_KEY_CAPS_LOCK,
		"context_menu":           C.GHOSTTY_KEY_CONTEXT_MENU,
		"control_left":           C.GHOSTTY_KEY_CONTROL_LEFT,
		"control_right":          C.GHOSTTY_KEY_CONTROL_RIGHT,
		"enter":                  C.GHOSTTY_KEY_ENTER,
		"meta_left":              C.GHOSTTY_KEY_META_LEFT,
		"meta_right":             C.GHOSTTY_KEY_META_RIGHT,
		"shift_left":             C.GHOSTTY_KEY_SHIFT_LEFT,
		"shift_right":            C.GHOSTTY_KEY_SHIFT_RIGHT,
		"space":                  C.GHOSTTY_KEY_SPACE,
		"tab":                    C.GHOSTTY_KEY_TAB,
		"convert":                C.GHOSTTY_KEY_CONVERT,
		"kana_mode":              C.GHOSTTY_KEY_KANA_MODE,
		"non_convert":            C.GHOSTTY_KEY_NON_CONVERT,
		"delete":                 C.GHOSTTY_KEY_DELETE,
		"end":                    C.GHOSTTY_KEY_END,
		"help":                   C.GHOSTTY_KEY_HELP,
		"home":                   C.GHOSTTY_KEY_HOME,
		"insert":                 C.GHOSTTY_KEY_INSERT,
		"page_down":              C.GHOSTTY_KEY_PAGE_DOWN,
		"page_up":                C.GHOSTTY_KEY_PAGE_UP,
		"arrow_down":             C.GHOSTTY_KEY_ARROW_DOWN,
		"arrow_left":             C.GHOSTTY_KEY_ARROW_LEFT,
		"arrow_right":            C.GHOSTTY_KEY_ARROW_RIGHT,
		"arrow_up":               C.GHOSTTY_KEY_ARROW_UP,
		"num_lock":               C.GHOSTTY_KEY_NUM_LOCK,
		"numpad_add":             C.GHOSTTY_KEY_NUMPAD_ADD,
		"numpad_backspace":       C.GHOSTTY_KEY_NUMPAD_BACKSPACE,
		"numpad_clear":           C.GHOSTTY_KEY_NUMPAD_CLEAR,
		"numpad_clear_entry":     C.GHOSTTY_KEY_NUMPAD_CLEAR_ENTRY,
		"numpad_comma":           C.GHOSTTY_KEY_NUMPAD_COMMA,
		"numpad_decimal":         C.GHOSTTY_KEY_NUMPAD_DECIMAL,
		"numpad_divide":          C.GHOSTTY_KEY_NUMPAD_DIVIDE,
		"numpad_enter":           C.GHOSTTY_KEY_NUMPAD_ENTER,
		"numpad_equal":           C.GHOSTTY_KEY_NUMPAD_EQUAL,
		"numpad_memory_add":      C.GHOSTTY_KEY_NUMPAD_MEMORY_ADD,
		"numpad_memory_clear":    C.GHOSTTY_KEY_NUMPAD_MEMORY_CLEAR,
		"numpad_memory_recall":   C.GHOSTTY_KEY_NUMPAD_MEMORY_RECALL,
		"numpad_memory_store":    C.GHOSTTY_KEY_NUMPAD_MEMORY_STORE,
		"numpad_memory_subtract": C.GHOSTTY_KEY_NUMPAD_MEMORY_SUBTRACT,
		"numpad_multiply":        C.GHOSTTY_KEY_NUMPAD_MULTIPLY,
		"numpad_paren_left":      C.GHOSTTY_KEY_NUMPAD_PAREN_LEFT,
		"numpad_paren_right":     C.GHOSTTY_KEY_NUMPAD_PAREN_RIGHT,
		"numpad_subtract":        C.GHOSTTY_KEY_NUMPAD_SUBTRACT,
		"numpad_separator":       C.GHOSTTY_KEY_NUMPAD_SEPARATOR,
		"numpad_up":              C.GHOSTTY_KEY_NUMPAD_UP,
		"numpad_down":            C.GHOSTTY_KEY_NUMPAD_DOWN,
		"numpad_right":           C.GHOSTTY_KEY_NUMPAD_RIGHT,
		"numpad_left":            C.GHOSTTY_KEY_NUMPAD_LEFT,
		"numpad_begin":           C.GHOSTTY_KEY_NUMPAD_BEGIN,
		"numpad_home":            C.GHOSTTY_KEY_NUMPAD_HOME,
		"numpad_end":             C.GHOSTTY_KEY_NUMPAD_END,
		"numpad_insert":          C.GHOSTTY_KEY_NUMPAD_INSERT,
		"numpad_delete":          C.GHOSTTY_KEY_NUMPAD_DELETE,
		"numpad_page_up":         C.GHOSTTY_KEY_NUMPAD_PAGE_UP,
		"numpad_page_down":       C.GHOSTTY_KEY_NUMPAD_PAGE_DOWN,
		"escape":                 C.GHOSTTY_KEY_ESCAPE,
		"fn":                     C.GHOSTTY_KEY_FN,
		"fn_lock":                C.GHOSTTY_KEY_FN_LOCK,
		"print_screen":           C.GHOSTTY_KEY_PRINT_SCREEN,
		"scroll_lock":            C.GHOSTTY_KEY_SCROLL_LOCK,
		"pause":                  C.GHOSTTY_KEY_PAUSE,
		"browser_back":           C.GHOSTTY_KEY_BROWSER_BACK,
		"browser_favorites":      C.GHOSTTY_KEY_BROWSER_FAVORITES,
		"browser_forward":        C.GHOSTTY_KEY_BROWSER_FORWARD,
		"browser_home":           C.GHOSTTY_KEY_BROWSER_HOME,
		"browser_refresh":        C.GHOSTTY_KEY_BROWSER_REFRESH,
		"browser_search":         C.GHOSTTY_KEY_BROWSER_SEARCH,
		"browser_stop":           C.GHOSTTY_KEY_BROWSER_STOP,
		"eject":                  C.GHOSTTY_KEY_EJECT,
		"launch_app_1":           C.GHOSTTY_KEY_LAUNCH_APP_1,
		"launch_app_2":           C.GHOSTTY_KEY_LAUNCH_APP_2,
		"launch_mail":            C.GHOSTTY_KEY_LAUNCH_MAIL,
		"media_play_pause":       C.GHOSTTY_KEY_MEDIA_PLAY_PAUSE,
		"media_select":           C.GHOSTTY_KEY_MEDIA_SELECT,
		"media_stop":             C.GHOSTTY_KEY_MEDIA_STOP,
		"media_track_next":       C.GHOSTTY_KEY_MEDIA_TRACK_NEXT,
		"media_track_previous":   C.GHOSTTY_KEY_MEDIA_TRACK_PREVIOUS,
		"power":                  C.GHOSTTY_KEY_POWER,
		"sleep":                  C.GHOSTTY_KEY_SLEEP,
		"audio_volume_down":      C.GHOSTTY_KEY_AUDIO_VOLUME_DOWN,
		"audio_volume_mute":      C.GHOSTTY_KEY_AUDIO_VOLUME_MUTE,
		"audio_volume_up":        C.GHOSTTY_KEY_AUDIO_VOLUME_UP,
		"wake_up":                C.GHOSTTY_KEY_WAKE_UP,
		"copy":                   C.GHOSTTY_KEY_COPY,
		"cut":                    C.GHOSTTY_KEY_CUT,
		"paste":                  C.GHOSTTY_KEY_PASTE,
	}
	for n := 0; n < 26; n++ {
		keys["key_"+string(rune('a'+n))] = C.GhosttyKey(C.GHOSTTY_KEY_A + n)
	}
	for n := 0; n < 10; n++ {
		keys["digit_"+strconv.Itoa(n)] = C.GhosttyKey(C.GHOSTTY_KEY_DIGIT_0 + n)
		keys["numpad_"+strconv.Itoa(n)] = C.GhosttyKey(C.GHOSTTY_KEY_NUMPAD_0 + n)
	}
	for n := 1; n <= 25; n++ {
		keys["f"+strconv.Itoa(n)] = C.GhosttyKey(C.GHOSTTY_KEY_F1 + n - 1)
	}
	return keys
}()

func (g *ghostScreen) encodeClientKey(input M) ([]byte, error) {
	key := wireKeys[str(input, "key")]
	action := C.GHOSTTY_KEY_ACTION_PRESS
	switch str(input, "action") {
	case "release":
		action = C.GHOSTTY_KEY_ACTION_RELEASE
	case "repeat":
		action = C.GHOSTTY_KEY_ACTION_REPEAT
	}
	base := rune(num(input, "unshifted_codepoint", 0))
	if base < 0 || base > 0x10ffff || (base >= 0xd800 && base <= 0xdfff) {
		base = 0
	}
	return g.encodeEvent(key, wireMods(str(input, "mods")), base, str(input, "text"), action, wireMods(str(input, "consumed_mods")), flag(input, "composing", false))
}

func (g *ghostScreen) encodeEvent(key C.GhosttyKey, mods int, base rune, value string, action, consumed int, composing bool) ([]byte, error) {
	if g == nil {
		return nil, fmt.Errorf("terminal unavailable")
	}
	var n C.size_t
	text := []byte(value)
	buf := make([]byte, 256+len(text)*8)
	rc := C.encode_key(g.ptr, key, C.GhosttyMods(mods), C.uint32_t(base), (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(text))), C.size_t(len(text)), C.int(action), C.GhosttyMods(consumed), C.bool(composing), (*C.uint8_t)(&buf[0]), C.size_t(len(buf)), &n)
	if rc != 0 {
		return nil, fmt.Errorf("could not encode keyboard event")
	}
	return buf[:int(n)], nil
}

func (g *ghostScreen) paste(text string) ([]byte, error) {
	bracketed, _ := g.mode(2004)
	data := append([]byte(text), 0)
	result := make([]byte, len(text)+12)
	var n C.size_t
	if C.ghostty_paste_encode((*C.char)(unsafe.Pointer(&data[0])), C.size_t(len(text)), C.bool(bracketed), (*C.uint8_t)(&result[0]), C.size_t(len(result)), &n) != C.GHOSTTY_SUCCESS {
		return nil, fmt.Errorf("could not encode paste")
	}
	return result[:int(n)], nil
}
