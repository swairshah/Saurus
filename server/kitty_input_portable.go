//go:build !ghostty || !cgo

package main

import (
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/charmbracelet/x/ansi"
)

// Kitty uses CSI u for printable keys and most functional keys. A subset of
// functional keys keep the final byte of their legacy escape sequence.
// https://sw.kovidgoyal.net/kitty/keyboard-protocol/
var kittyFunctional = func() map[string]int {
	keys := map[string]int{
		"escape": 27, "enter": 13, "tab": 9, "backspace": 127,
		"caps_lock": 57358, "scroll_lock": 57359, "num_lock": 57360,
		"print_screen": 57361, "pause": 57362,
		"shift_left": 57441, "control_left": 57442, "alt_left": 57443, "meta_left": 57444,
		"shift_right": 57447, "control_right": 57448, "alt_right": 57449, "meta_right": 57450,
	}
	for n := 13; n <= 25; n++ {
		keys["f"+strconv.Itoa(n)] = 57376 + n - 13
	}
	for n, name := range strings.Fields(`0 1 2 3 4 5 6 7 8 9 decimal divide multiply subtract add enter equal separator
        left right up down page_up page_down home end insert delete begin`) {
		keys["numpad_"+name] = 57399 + n
	}
	return keys
}()

// The base layout is the physical US position, even when the input source
// produced a different unshifted character (for example Y on a QWERTZ layout).
func baseLayoutRune(name string) rune {
	switch {
	case len(name) == 5 && strings.HasPrefix(name, "key_"):
		return rune(name[4])
	case len(name) == 7 && strings.HasPrefix(name, "digit_"):
		return rune(name[6])
	case name == "space":
		return ' '
	case len(keySymbols[name]) == 1:
		return rune(keySymbols[name][0])
	case name == "numpad_equal":
		return '='
	case name != "numpad_enter" && strings.HasPrefix(name, "numpad_"):
		return rune(keypadKeys[name].literal)
	}
	return 0
}

func terminalModifier(mods int) int {
	// In wireMods Ctrl precedes Alt and the lock bits precede sided modifiers.
	return 1 + (mods & shiftMod) + ((mods & altMod) >> 1) + ((mods & ctrlMod) << 1) + (mods & superMod) + ((mods & 48) << 2)
}

func encodeKittyKey(k inputKey, flags uint8, action string, consumed int, composing bool) []byte {
	name, text, mods := k.name, k.text, k.mods
	release := action == "release"
	all := flags&ansi.KittyReportAllKeysAsEscapeCodes != 0
	events := flags&ansi.KittyReportEventTypes != 0
	if release && !events {
		return nil
	}
	first, n := utf8.DecodeRuneInString(text)
	printable := text != "" && !unicode.IsControl(first)
	number := kittyFunctional[name]
	functional := number != 0
	modifier := number >= 57441 || name == "caps_lock" || name == "num_lock"
	if composing && !modifier {
		return nil
	}
	// Without all-keys reporting, a shell must still be able to read
	// ordinary text and the three editing keys in their conventional form.
	editing := name == "enter" || name == "tab" || name == "backspace"
	if name == "backspace" && printable {
		return nil
	}
	if !all {
		if release && editing {
			return nil
		}
		if !release && printable && (mods&^consumed)&shortcutMods == 0 {
			if name == "tab" {
				return []byte{'\t'}
			}
			return []byte(text)
		}
		if editing && mods&shortcutMods == 0 {
			return []byte{byte(number)}
		}
		if modifier {
			return nil
		}
	}
	if name == "enter" && printable {
		return []byte(text)
	}
	final := byte('u')
	if !functional {
		symbol := keySymbol(name)
		switch {
		case name == "f3":
			number, final = 13, '~'
		case legacyFinal[symbol] != 0:
			number, final = 1, legacyFinal[symbol]
		case legacyTildeKeys[symbol] != 0 && name != "help" && name != "context_menu":
			number, final = legacyTildeKeys[symbol], '~'
		case k.base > 0 && utf8.ValidRune(k.base):
			number = int(k.base)
		case !release:
			return []byte(text)
		default:
			return nil
		}
	}
	var out strings.Builder
	mod := terminalModifier(mods)
	out.WriteString("\x1b[")
	letter := final != 'u' && final != '~'
	if letter && !events && mod == 1 {
		out.WriteByte(final)
		return []byte(out.String())
	}
	out.WriteString(strconv.Itoa(number))
	if flags&ansi.KittyReportAlternateKeys != 0 && final == 'u' && !unicode.IsControl(rune(number)) {
		// A sequence of composed characters has no single physical equivalent.
		single := n == len(text)
		shifted := mods&shiftMod != 0 && text != "" && int(first) != number && (single || functional)
		if shifted {
			out.WriteByte(':')
			out.WriteString(strconv.Itoa(int(first)))
		}
		if layout := baseLayoutRune(name); single && layout != 0 && int(layout) != number && layout != first {
			if !shifted {
				out.WriteByte(':')
			}
			out.WriteByte(':')
			out.WriteString(strconv.Itoa(int(layout)))
		}
	}
	event := 0
	if events {
		switch {
		case release:
			event = 3
		case action == "repeat":
			event = 2
		case letter:
			event = 1
		}
	}
	associated := flags&ansi.KittyReportAssociatedKeys != 0 && !release && printable && final == 'u' && mods&(ctrlMod|altMod|superMod) == 0
	if mod != 1 || event != 0 {
		out.WriteByte(';')
		out.WriteString(strconv.Itoa(mod))
		if event != 0 {
			out.WriteByte(':')
			out.WriteByte('0' + byte(event))
		}
	} else if associated {
		out.WriteByte(';')
	}
	if associated {
		out.WriteByte(';')
		for i, r := range text {
			if i > 0 {
				out.WriteByte(':')
			}
			out.WriteString(strconv.Itoa(int(r)))
		}
	}
	out.WriteByte(final)
	return []byte(out.String())
}
