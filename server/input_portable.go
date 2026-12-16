//go:build !ghostty || !cgo

package main

import (
	"fmt"
	"strconv"
	"strings"
)

// Keep the portable server's paste framing and control byte substitutions
// aligned with Ghostty. Raw writes remain byte-for-byte.
func (g *ghostScreen) paste(text string) ([]byte, error) {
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

var legacyTildeKeys = map[string]int{
	"help": 28, "context_menu": 29,
	"insert": 2, "delete": 3, "pageup": 5, "pagedown": 6,
	"f5": 15, "f6": 17, "f7": 18, "f8": 19, "f9": 20, "f10": 21, "f11": 23, "f12": 24,
	"f13": 25, "f14": 26, "f15": 28, "f16": 29, "f17": 31, "f18": 32, "f19": 33, "f20": 34,
	"f21": 42, "f22": 43, "f23": 44, "f24": 45, "f25": 46,
}

func (g *ghostScreen) encodeClientKey(input M) ([]byte, error) {
	if str(input, "action") == "release" || flag(input, "composing", false) {
		return nil, nil
	}
	k := inputKey{name: logicalKey(input), text: str(input, "text"), base: rune(num(input, "unshifted_codepoint", 0))}
	k.mods = wireMods(str(input, "mods")) &^ wireMods(str(input, "consumed_mods")) & 15
	if suffix, ok := strings.CutPrefix(k.name, "numpad_"); ok {
		switch suffix {
		case "enter", "left", "right", "up", "down", "begin", "home", "end", "delete", "insert", "page_up", "page_down":
			k.name = strings.ReplaceAll(suffix, "_", "")
		case "add", "subtract", "divide", "multiply", "decimal":
			k.text = map[string]string{"add": "+", "subtract": "-", "multiply": "*", "divide": "/", "decimal": "."}[suffix]
		default:
			if len(suffix) == 1 {
				k.text = suffix
			}
		}
	}
	if k.text == "" && k.mods&(ctrlMod|altMod) != 0 {
		if k.base == 0 && len(k.name) == 1 {
			k.base = rune(k.name[0])
		}
		if k.name == "space" {
			k.base = ' '
		}
		if k.base > 0 {
			k.text = string(k.base)
		}
	}
	prefix := ""
	if k.mods&altMod != 0 {
		prefix = "\x1b"
	}
	if k.text != "" {
		if k.mods&superMod != 0 {
			return nil, nil
		}
		if k.mods&ctrlMod != 0 {
			if k.mods&shiftMod != 0 {
				return nil, nil
			}
			if k.base >= '3' && k.base <= '7' {
				return append([]byte(prefix), byte(k.base-'3'+27)), nil
			}
			switch k.base {
			case '0', '1', '9':
				return []byte(prefix + string(k.base)), nil
			case '8':
				return append([]byte(prefix), 127), nil
			case '/':
				return append([]byte(prefix), 31), nil
			}
			if k.name == "space" || k.base == '2' {
				return []byte(prefix + "\x00"), nil
			}
			if k.base >= 'a' && k.base <= 'z' || strings.ContainsRune("\\]_^", k.base) {
				return append([]byte(prefix), byte(k.base)&31), nil
			}
			return nil, nil
		}
		return []byte(prefix + k.text), nil
	}
	modifier := 1 + (k.mods & shiftMod) + ((k.mods & altMod) >> 1) + ((k.mods & ctrlMod) << 1) + (k.mods & superMod)
	if last := map[string]string{"begin": "E", "up": "A", "down": "B", "right": "C", "left": "D", "home": "H", "end": "F", "f1": "P", "f2": "Q", "f3": "R", "f4": "S"}[k.name]; last != "" {
		if modifier != 1 {
			return []byte(fmt.Sprintf("\x1b[1;%d%s", modifier, last)), nil
		}
		if cursor, _ := g.mode(1); cursor || k.name[0] == 'f' {
			return []byte("\x1bO" + last), nil
		}
		return []byte("\x1b[" + last), nil
	}
	fn := legacyTildeKeys[k.name]
	if fn > 0 {
		if modifier != 1 {
			return []byte(fmt.Sprintf("\x1b[%d;%d~", fn, modifier)), nil
		}
		return []byte("\x1b[" + strconv.Itoa(fn) + "~"), nil
	}
	if k.name == "tab" && k.mods == shiftMod {
		return []byte("\x1b[Z"), nil
	}
	if code := map[string]int{"enter": 13, "esc": 27, "tab": 9}[k.name]; code > 0 {
		if k.mods&^altMod != 0 {
			return []byte(fmt.Sprintf("\x1b[27;%d;%d~", modifier, code)), nil
		}
		return append([]byte(prefix), byte(code)), nil
	}
	if k.name == "backspace" {
		if k.mods&ctrlMod != 0 {
			return []byte(prefix + "\x08"), nil
		}
		return []byte(prefix + "\x7f"), nil
	}
	// A key without a legacy encoding must never type its name into the PTY.
	return nil, nil
}
