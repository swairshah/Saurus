//go:build !ghostty || !cgo

package main

import (
	"fmt"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Keep the portable server's paste framing and control byte substitutions
// aligned with Ghostty. Raw writes remain byte-for-byte.
func (g *ghostScreen) paste(text string) ([]byte, error) {
	if text == "" {
		return nil, nil
	}
	bracketed, _ := g.mode(2004)
	data := []byte(text)
	for i, c := range data {
		switch c {
		case 0, 3, 4, 5, 8, 15, 17, 18, 19, 21, 22, 23, 26, 27, 28, 127:
			data[i] = ' '
		case '\n':
			if !bracketed {
				data[i] = '\r'
			}
		}
	}
	if bracketed {
		return append(append([]byte("\x1b[200~"), data...), "\x1b[201~"...), nil
	}
	return data, nil
}

const shortcutMods = shiftMod | ctrlMod | altMod | superMod

var legacyFinal = map[string]byte{
	"up": 'A', "down": 'B', "right": 'C', "left": 'D', "begin": 'E', "end": 'F', "home": 'H',
	"f1": 'P', "f2": 'Q', "f3": 'R', "f4": 'S',
}

var legacyTildeKeys = map[string]int{
	"help": 28, "context_menu": 29,
	"insert": 2, "delete": 3, "pageup": 5, "pagedown": 6,
	"f5": 15, "f6": 17, "f7": 18, "f8": 19, "f9": 20, "f10": 21, "f11": 23, "f12": 24,
	"f13": 25, "f14": 26, "f15": 28, "f16": 29, "f17": 31, "f18": 32, "f19": 33, "f20": 34,
	"f21": 42, "f22": 43, "f23": 44, "f24": 45, "f25": 46,
}

func (g *ghostScreen) encodeClientKey(input M) ([]byte, error) {
	k := inputKey{
		name: str(input, "key"), text: str(input, "text"),
		base: rune(num(input, "unshifted_codepoint", 0)), mods: wireMods(str(input, "mods")),
	}
	action, composing := str(input, "action"), flag(input, "composing", false)
	consumed := wireMods(str(input, "consumed_mods"))
	// Option can produce a character instead of acting as a shortcut.
	if k.text != "" && consumed&altMod != 0 {
		k.mods &^= altMod
	}
	if flags := g.keyboard().flags(); flags != 0 {
		return encodeKittyKey(k, flags, action, consumed, composing), nil
	}
	if action == "release" || composing {
		return nil, nil
	}
	k.mods &= shortcutMods
	return g.legacyKey(k), nil
}

func (g *ghostScreen) legacyKey(k inputKey) []byte {
	name := keySymbol(k.name)
	modifier := terminalModifier(k.mods)
	if suffix, ok := strings.CutPrefix(name, "numpad_"); ok {
		switch suffix {
		case "left", "right", "up", "down", "begin", "home", "end", "delete", "insert", "page_up", "page_down":
			name = strings.ReplaceAll(suffix, "_", "")
		default:
			if pad, found := keypadKeys[name]; found {
				return g.keypadKey(pad, modifier)
			}
		}
	}
	if last := legacyFinal[name]; last != 0 {
		if modifier != 1 {
			if name == "f3" {
				// CSI 1;modifier R would be a cursor position report.
				return []byte(fmt.Sprintf("\x1b[13;%d~", modifier))
			}
			return []byte(fmt.Sprintf("\x1b[1;%d%c", modifier, last))
		}
		if cursor, _ := g.mode(1); cursor || name[0] == 'f' {
			return []byte{27, 'O', last}
		}
		return []byte{27, '[', last}
	}
	if fn := legacyTildeKeys[name]; fn > 0 {
		if modifier != 1 {
			return []byte(fmt.Sprintf("\x1b[%d;%d~", fn, modifier))
		}
		return []byte("\x1b[" + strconv.Itoa(fn) + "~")
	}
	prefix := ""
	if k.mods&altMod != 0 {
		prefix = "\x1b"
	}
	first, n := utf8.DecodeRuneInString(k.text)
	printable := k.text != "" && !unicode.IsControl(first)
	if name == "tab" && k.mods == shiftMod && !g.modifyOtherKeys {
		return []byte("\x1b[Z")
	}
	if code := map[string]int{"enter": 13, "esc": 27, "tab": 9}[name]; code > 0 && (name == "tab" || !printable) {
		if k.mods&^altMod != 0 || (g.modifyOtherKeys && k.mods != 0) {
			return []byte(fmt.Sprintf("\x1b[27;%d;%d~", modifier, code))
		}
		return append([]byte(prefix), byte(code))
	}
	if name == "backspace" {
		if printable {
			return nil
		}
		backarrow, _ := g.mode(67)
		if k.mods != 0 && k.mods != ctrlMod {
			if g.modifyOtherKeys {
				return []byte(fmt.Sprintf("\x1b[27;%d;127~", modifier))
			}
			backarrow = false
		}
		if (k.mods&ctrlMod != 0) != backarrow {
			return []byte(prefix + "\x08")
		}
		return []byte(prefix + "\x7f")
	}
	// Level 2 reports a single modified character. With Shift alone,
	// the printable punctuation and digits below @ remain ordinary text.
	if g.modifyOtherKeys && k.mods != 0 && n > 0 && n == len(k.text) {
		if k.mods != shiftMod || first == ' ' || (first >= '@' && first <= 127) {
			return []byte(fmt.Sprintf("\x1b[27;%d;%d~", modifier, first))
		}
	}
	return g.legacyText(k, first, n, prefix)
}

func (g *ghostScreen) legacyText(k inputKey, first rune, n int, prefix string) []byte {
	if k.mods&ctrlMod != 0 {
		if c, ok := legacyControl(k); ok {
			return append([]byte(prefix), c)
		}
		// Preserve a single character that has no unambiguous control byte.
		if n > 0 && n == len(k.text) {
			mods := k.mods & (ctrlMod | altMod | shiftMod)
			if mods&shiftMod != 0 {
				if first >= 'A' && first <= 'Z' {
					first += 'a' - 'A'
				}
				if first != k.base {
					mods &^= shiftMod
				}
			}
			return []byte(fmt.Sprintf("\x1b[%d;%du", first, terminalModifier(mods)))
		}
	}
	// An unconsumed Option chord uses its unshifted position when the
	// input source generated multi-byte text (for example Option-B on US).
	if enabled, _ := g.mode(1036); enabled && prefix != "" {
		if len(k.text) != 1 && k.base > 0 && utf8.ValidRune(k.base) {
			return []byte(prefix + string(k.base))
		}
		if k.text != "" {
			return []byte(prefix + k.text)
		}
	}
	if k.mods&superMod != 0 {
		return nil
	}
	return []byte(k.text)
}

type keypadCode struct{ literal, ss3 byte }

var keypadKeys = map[string]keypadCode{
	"numpad_0": {'0', 'p'}, "numpad_1": {'1', 'q'}, "numpad_2": {'2', 'r'},
	"numpad_3": {'3', 's'}, "numpad_4": {'4', 't'}, "numpad_5": {'5', 'u'},
	"numpad_6": {'6', 'v'}, "numpad_7": {'7', 'w'}, "numpad_8": {'8', 'x'}, "numpad_9": {'9', 'y'},
	"numpad_decimal": {'.', 'n'}, "numpad_divide": {'/', 'o'}, "numpad_multiply": {'*', 'j'},
	"numpad_subtract": {'-', 'm'}, "numpad_add": {'+', 'k'}, "numpad_enter": {'\r', 'M'},
}

// DECKPAM uses SS3 unless the terminal is ignoring application keypad mode.
func (g *ghostScreen) keypadKey(key keypadCode, modifier int) []byte {
	app, _ := g.mode(66)
	ignore, _ := g.mode(1035)
	if !app || ignore {
		return []byte{key.literal}
	}
	if modifier == 1 {
		return []byte{27, 'O', key.ss3}
	}
	return []byte(fmt.Sprintf("\x1bO%d%c", modifier, key.ss3))
}

// Ghostty accepts an ASCII control chord from the layout's text. When a
// non-Latin layout produces no ASCII text, Ctrl can use the physical position.
func legacyControl(k inputKey) (byte, bool) {
	if k.mods&superMod != 0 {
		return 0, false
	}
	var c rune
	if len(k.text) == 1 {
		c = rune(k.text[0])
		if c >= 'A' && c <= 'Z' && k.mods&shiftMod == 0 {
			c = k.base
		}
	} else if k.mods&shiftMod == 0 {
		c = baseLayoutRune(k.name)
	}
	switch c {
	case 'i', 'm', '[':
		// Don't accidentally send Tab, Return or Escape.
		return 0, false
	case '0', '1', '9':
		return byte(c), true
	case ' ', '2':
		return 0, true
	case '@':
		return 0, k.mods&shiftMod == 0
	case '3', '4', '5', '6', '7':
		return byte(c - '3' + 27), true
	case '8', '?':
		return 127, true
	case '/':
		return 31, true
	}
	return byte(c) & 31, c >= 'a' && c <= 'z' || strings.ContainsRune("\\]_^", c)
}
