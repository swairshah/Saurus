package main

import (
	"fmt"
	"strconv"
	"strings"
)

// block.event acknowledges delivery without the byte count of terminal.write.
// Focus starts inside the terminal and only transitions are reported to the PTY.
func (d *Server) terminalEvent(peer *Peer, b *Block, event M) error {
	payload := obj(event, "payload")
	var data []byte
	var err error
	switch kind := str(event, "type"); kind {
	case "key":
		data, err = b.ghost.encodeClientKey(payload)
	case "paste":
		data, err = b.ghost.paste(str(payload, "text"))
	case "focus":
		action := str(payload, "action")
		if action != "out" && action != "in" || b.focusOut == (action == "out") {
			return nil
		}
		if enabled, _ := b.ghost.mode(1004); enabled {
			seq := "\x1b[I"
			if action == "out" {
				seq = "\x1b[O"
			}
			if err := b.write([]byte(seq)); err != nil {
				return err
			}
		}
		b.focusOut = action == "out"
		return nil
	case "mouse", "wheel":
		if _, ok := event["payload"].(M); event["payload"] != nil && !ok {
			return badRequest("expected a pointer event object")
		}
		return b.pointerEvent(kind, payload, &peer.pointer, d.terminalEvents(b))
	default:
		return badRequest(fmt.Sprintf("event type %q is not supported by this server", kind))
	}
	if err != nil || len(data) == 0 {
		return err
	}
	if str(event, "type") == "key" {
		return b.writeKey(data)
	}
	return b.write(data)
}

// Typed input returns a scrolled viewport to the prompt. Raw terminal writes
// and paste events leave the user's position alone.
func (b *Block) writeKey(data []byte) error {
	if err := b.write(data); err != nil {
		return err
	}
	b.followOutput()
	return nil
}

type inputKey struct {
	name string
	mods int
	text string
	base rune
}

const (
	shiftMod = 1 << iota
	ctrlMod
	altMod
	superMod
)

func wireMods(value string) int {
	mods := 0
	for _, v := range strings.Split(value, "+") {
		switch v {
		case "ctrl", "control":
			mods |= ctrlMod
		case "alt", "option":
			mods |= altMod
		case "shift":
			mods |= shiftMod
		case "super", "cmd", "command":
			mods |= superMod
		case "caps_lock":
			mods |= 1 << 4
		case "num_lock":
			mods |= 1 << 5
		case "shift_side":
			mods |= 1 << 6
		case "ctrl_side":
			mods |= 1 << 7
		case "alt_side":
			mods |= 1 << 8
		case "super_side":
			mods |= 1 << 9
		}
	}
	return mods
}

const keyBases = "`1234567890-=[]\\;',./"
const keyShifted = "~!@#$%^&*()_+{}|:\"<>?"

var inputNames = map[string]string{
	"esc": "escape", "return": "enter", "page_up": "pageup", "page_down": "pagedown",
	"arrow_up": "up", "arrow_down": "down", "arrow_left": "left", "arrow_right": "right",
	"pgup": "pageup", "pgdn": "pagedown", "plus": "+", "minus": "-",
}

func parseInputKey(key string) (inputKey, error) {
	var k inputKey
	key = strings.ToLower(key)
	for len(key) > 1 && strings.Contains(key, "+") {
		mod, tail, _ := strings.Cut(key, "+")
		switch mod {
		case "ctrl", "control":
			k.mods |= ctrlMod
		case "shift":
			k.mods |= shiftMod
		case "alt", "option":
			k.mods |= altMod
		case "super", "cmd", "command":
			k.mods |= superMod
		default:
			return k, fmt.Errorf("unknown modifier %q", mod)
		}
		key = tail
	}
	if s := inputNames[key]; s != "" {
		key = s
	}
	if s := keySymbols[key]; s != "" && len(s) == 1 {
		key = s
	}
	switch key {
	case "enter", "tab", "backspace", "escape", "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "insert", "delete":
	case "space", " ":
		key = "space"
		k.base = ' '
		k.text = " "
	default:
		if strings.HasPrefix(key, "f") && len(key) > 1 {
			n, e := strconv.Atoi(key[1:])
			if e != nil || n < 1 || n > 25 {
				return k, fmt.Errorf("unknown function key %q", key)
			}
			key = fmt.Sprintf("f%d", n)
		} else if len(key) == 1 && key[0] >= 33 && key[0] <= 126 {
			if i := strings.IndexByte(keyShifted, key[0]); i >= 0 {
				key = string(keyBases[i])
				k.mods |= shiftMod
			}
			k.base = rune(key[0])
			k.text = key
			if k.mods&shiftMod != 0 {
				if i := strings.IndexByte(keyBases, key[0]); i >= 0 {
					k.text = string(keyShifted[i])
				} else {
					k.text = strings.ToUpper(key)
				}
			}
		} else {
			return k, fmt.Errorf("unknown key %q", key)
		}
	}
	k.name = key
	return k, nil
}

// Build one write only after every part has been checked and encoded.
func (b *Block) encodeParts(args M) ([]byte, error) {
	parts, ok := args["parts"].([]any)
	if !ok {
		return nil, fmt.Errorf("expected an array of input parts")
	}
	var buf []byte
	for i, x := range parts {
		part, ok := x.(M)
		if !ok || len(part) != 1 {
			return nil, fmt.Errorf("parts[%d]: expected exactly one of text, paste or key", i)
		}
		switch {
		case part["text"] != nil:
			v, ok := part["text"].(string)
			if !ok {
				return nil, fmt.Errorf("parts[%d]: expected text", i)
			}
			buf = append(buf, v...)
		case part["paste"] != nil:
			v, ok := part["paste"].(string)
			if !ok {
				return nil, fmt.Errorf("parts[%d]: expected paste text", i)
			}
			paste, e := b.ghost.paste(v)
			if e != nil {
				return nil, e
			}
			buf = append(buf, paste...)
		case part["key"] != nil:
			k, e := parseInputKey(str(part, "key"))
			if e != nil {
				return nil, fmt.Errorf("parts[%d]: %w", i, e)
			}
			data, e := b.ghost.encodeKey(k)
			if e != nil {
				return nil, e
			}
			buf = append(buf, data...)
		default:
			return nil, fmt.Errorf("parts[%d]: expected text, paste or key", i)
		}
	}
	return buf, nil
}
