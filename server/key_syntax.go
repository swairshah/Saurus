package main

import (
	"fmt"
	"strconv"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// Physical shortcuts use KeyboardEvent.code. Keep these separate from
// characters: [Slash] always refers to the same position on the keyboard.
var physicalCodes = func() map[string]string {
	codes := map[string]string{}
	for _, name := range strings.Fields(`Backquote Backslash BracketLeft BracketRight Comma Equal IntlBackslash IntlRo IntlYen
		Minus Period Quote Semicolon Slash Backspace CapsLock ContextMenu Enter Space Tab Convert KanaMode NonConvert
		Delete End Help Home Insert PageDown PageUp ArrowDown ArrowLeft ArrowRight ArrowUp NumLock NumpadAdd
		NumpadBackspace NumpadClear NumpadClearEntry NumpadComma NumpadDecimal NumpadDivide NumpadEnter NumpadEqual
		NumpadMemoryAdd NumpadMemoryClear NumpadMemoryRecall NumpadMemoryStore NumpadMemorySubtract NumpadMultiply
		NumpadParenLeft NumpadParenRight NumpadSubtract NumpadSeparator NumpadUp NumpadDown NumpadRight NumpadLeft
        NumpadBegin NumpadHome NumpadEnd NumpadInsert NumpadDelete NumpadPageUp NumpadPageDown Escape Fn FnLock PrintScreen ScrollLock Pause BrowserBack
		BrowserFavorites BrowserForward BrowserHome BrowserRefresh BrowserSearch BrowserStop Eject LaunchApp1 LaunchApp2
		LaunchMail MediaPlayPause MediaSelect MediaStop MediaTrackNext MediaTrackPrevious Power Sleep AudioVolumeDown
		AudioVolumeMute AudioVolumeUp WakeUp Copy Cut Paste`) {
		codes[strings.ToLower(name)] = name
	}
	for c := 'a'; c <= 'z'; c++ {
		codes["key"+string(c)] = "Key" + strings.ToUpper(string(c))
	}
	for i := 0; i <= 9; i++ {
		n := strconv.Itoa(i)
		codes["digit"+n] = "Digit" + n
		codes["numpad"+n] = "Numpad" + n
	}
	for i := 1; i <= 25; i++ {
		n := strconv.Itoa(i)
		codes["f"+n] = "F" + n
	}
	return codes
}()

var namedKeys = func() map[string]string {
	m := map[string]string{"plus": "+", "escape": "esc", "arrow_up": "up", "arrow_down": "down", "arrow_right": "right", "arrow_left": "left", "page_up": "pageup", "page_down": "pagedown"}
	for _, name := range strings.Fields(`esc backspace caps_lock context_menu enter space tab convert kana_mode non_convert delete end
		help home insert pagedown pageup down left right up num_lock numpad_add numpad_backspace numpad_clear
		numpad_clear_entry numpad_comma numpad_decimal numpad_divide numpad_enter numpad_equal numpad_memory_add
		numpad_memory_clear numpad_memory_recall numpad_memory_store numpad_memory_subtract numpad_multiply numpad_paren_left
		numpad_paren_right numpad_subtract fn fn_lock print_screen scroll_lock pause browser_back browser_favorites
		browser_forward browser_home browser_refresh browser_search browser_stop eject launch_app_1 launch_app_2 launch_mail
		media_play_pause media_select media_stop media_track_next media_track_previous power sleep audio_volume_down
		audio_volume_mute audio_volume_up wake_up copy cut paste numpad_separator numpad_up numpad_down numpad_left numpad_right
        numpad_begin numpad_home numpad_end numpad_insert numpad_delete numpad_page_up numpad_page_down`) {
		m[name] = name
	}
	for i := 0; i <= 9; i++ {
		name := "numpad_" + strconv.Itoa(i)
		m[name] = name
	}
	return m
}()

func baseKey(raw string) (string, error) {
	s := strings.ToLower(raw)
	if len(s) == 1 && (strings.Contains(keyBases+"+>", s) || s[0] >= 'a' && s[0] <= 'z') {
		return s, nil
	}
	if k := namedKeys[s]; k != "" {
		return k, nil
	}
	if strings.HasPrefix(s, "f") {
		if n, e := strconv.Atoi(s[1:]); e == nil && n >= 1 && n <= 25 {
			return "f" + strconv.Itoa(n), nil
		}
	}
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
		if name := physicalCodes[s[1:len(s)-1]]; name != "" {
			return "[" + name + "]", nil
		}
		return "", fmt.Errorf("unknown physical key %q", raw)
	}
	return "", fmt.Errorf("unknown key %q", raw)
}

func parseChord(raw string) (string, error) {
	value := strings.TrimSpace(raw)
	parts := strings.Split(value, "+")
	if value == "+" {
		parts = []string{"+"}
	} else if strings.HasSuffix(value, "++") {
		parts = append(parts[:len(parts)-2], "+")
	}
	var key string
	var mods [4]bool
	for _, part := range parts {
		part = strings.TrimSpace(part)
		switch strings.ToLower(part) {
		case "ctrl", "control":
			mods[0] = true
		case "alt", "opt", "option":
			mods[1] = true
		case "shift":
			mods[2] = true
		case "cmd", "command", "super", "meta", "win":
			mods[3] = true
		case "":
			return "", fmt.Errorf("invalid key binding %q", raw)
		default:
			name, e := baseKey(part)
			if e != nil {
				return "", e
			}
			if key != "" {
				return "", fmt.Errorf("key binding %q has multiple keys", raw)
			}
			key = name
		}
	}
	if key == "" {
		return "", fmt.Errorf("key binding %q is missing a key", raw)
	}
	var prefix string
	for i, name := range []string{"ctrl+", "alt+", "shift+", "cmd+"} {
		if mods[i] {
			prefix += name
		}
	}
	return prefix + key, nil
}

// A separator immediately after a modifier or at the start of a stroke
// is the literal greater-than key. For example ctrl+>>z has two strokes.
func parseSequence(s string) ([]string, error) {
	var keys []string
	start := 0
	for i := 0; i <= len(s); i++ {
		if i != len(s) && s[i] != '>' {
			continue
		}
		raw := s[start:i]
		part := strings.TrimSpace(raw)
		if i < len(s) && (part == "" || (strings.HasSuffix(part, "+") && part != "+" && !strings.HasSuffix(part, "++"))) &&
			(i+1 == len(s) || s[i+1] == '>') {
			continue
		}
		if part == "" {
			return nil, fmt.Errorf("key sequence %q has an empty key", s)
		}
		k, e := parseChord(raw)
		if e != nil {
			if start > 0 || i < len(s) {
				return nil, fmt.Errorf("key sequence %q: key %d: %w", s, len(keys)+1, e)
			}
			return nil, e
		}
		keys = append(keys, k)
		start = i + 1
	}
	return keys, nil
}

func normalizeKeys(L *lua.LState) int {
	keys, e := parseSequence(L.CheckString(1))
	if e != nil {
		return push(L, nil, e)
	}
	L.Push(lua.LString(strings.Join(keys, ">")))
	L.Push(toLua(L, keys))
	return 2
}
