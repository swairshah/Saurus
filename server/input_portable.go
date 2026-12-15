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
	data := []byte(text)
	for i, c := range data {
		switch c {
		case 0, 3, 4, 5, 8, 15, 17, 18, 19, 21, 22, 23, 26, 27, 28, 127:
			data[i] = ' '
		case '\n':
			if !g.bracketed {
				data[i] = '\r'
			}
		}
	}
	if g.bracketed {
		return append(append([]byte("\x1b[200~"), data...), "\x1b[201~"...), nil
	}
	return data, nil
}

func (g *ghostScreen) encodeClientKey(input M) ([]byte, error) {
	if str(input, "action") == "release" || flag(input, "composing", false) {
		return nil, nil
	}
	name := logicalKey(M{"key": input["key"]})
	if name == "numpad_enter" {
		name = "enter"
	}
	k, err := parseInputKey(name)
	text := str(input, "text")
	if err != nil {
		return []byte(text), nil
	}
	k.mods = wireMods(str(input, "mods")) &^ wireMods(str(input, "consumed_mods")) & 15
	if k.text != "" && k.mods&ctrlMod == 0 {
		if text == "" {
			return nil, nil
		}
		k.text = text
	}
	return g.encodeKey(k)
}

func (g *ghostScreen) encodeKey(k inputKey) ([]byte, error) {
	if k.mods&superMod != 0 {
		return nil, nil
	}
	prefix := ""
	if k.mods&altMod != 0 {
		prefix = "\x1b"
	}
	if k.text != "" {
		if k.mods&ctrlMod != 0 {
			if k.mods&shiftMod != 0 {
				return nil, nil
			}
			if k.name == "space" {
				return []byte(prefix + "\x00"), nil
			}
			if k.base >= 'a' && k.base <= 'z' || strings.ContainsRune("\\]_^", k.base) {
				return append([]byte(prefix), byte(k.base)&31), nil
			}
			return nil, nil
		}
		return []byte(prefix + k.text), nil
	}
	modifier := 1 + (k.mods & shiftMod) + ((k.mods & altMod) >> 1) + ((k.mods & ctrlMod) << 1)
	if last := map[string]string{"up": "A", "down": "B", "right": "C", "left": "D", "home": "H", "end": "F", "f1": "P", "f2": "Q", "f3": "R", "f4": "S"}[k.name]; last != "" {
		if modifier != 1 {
			return []byte(fmt.Sprintf("\x1b[1;%d%s", modifier, last)), nil
		}
		if g.cursor || k.name[0] == 'f' {
			return []byte("\x1bO" + last), nil
		}
		return []byte("\x1b[" + last), nil
	}
	fn := map[string]int{"insert": 2, "delete": 3, "pageup": 5, "pagedown": 6, "f5": 15, "f6": 17, "f7": 18, "f8": 19, "f9": 20, "f10": 21, "f11": 23, "f12": 24}[k.name]
	if fn > 0 {
		if modifier != 1 {
			return []byte(fmt.Sprintf("\x1b[%d;%d~", fn, modifier)), nil
		}
		return []byte("\x1b[" + strconv.Itoa(fn) + "~"), nil
	}
	if k.name == "tab" && k.mods == shiftMod {
		return []byte("\x1b[Z"), nil
	}
	if k.name == "enter" && k.mods&(ctrlMod|shiftMod) != 0 {
		return []byte(fmt.Sprintf("\x1b[27;%d;13~", modifier)), nil
	}
	if strings.HasPrefix(k.name, "f") {
		return nil, fmt.Errorf("unsupported portable key %q", k.name)
	}
	return []byte(prefix + keyBytes(k.name)), nil
}
