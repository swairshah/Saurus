package main

import (
	"fmt"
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

var logicalPositions = func() map[string]string {
	positions := map[string]string{
		"up": "arrow_up", "down": "arrow_down", "left": "arrow_left", "right": "arrow_right",
		"+": "unidentified", ">": "unidentified",
	}
	for name, symbol := range keySymbols {
		positions[symbol] = name
	}
	return positions
}()

// Synthetic keys follow the same binding syntax as rex.bind. Preserve the
// physical key separately from its character on a US keyboard.
func parseInputKey(raw string) (inputKey, error) {
	var k inputKey
	if strings.TrimSpace(raw) == "" {
		return k, fmt.Errorf("key binding is empty")
	}
	chord, err := parseChord(raw)
	if err != nil {
		return k, err
	}
	for len(chord) > 1 && strings.Contains(chord, "+") {
		mod, tail, _ := strings.Cut(chord, "+")
		k.mods |= wireMods(mod)
		chord = tail
	}

	switch {
	case len(chord) > 2 && chord[0] == '[':
		k.name = physicalKeyName(chord[1 : len(chord)-1])
	case logicalPositions[chord] != "":
		k.name = logicalPositions[chord]
	case len(chord) == 1 && chord[0] >= 'a' && chord[0] <= 'z':
		k.name = "key_" + chord
	case len(chord) == 1 && chord[0] >= '0' && chord[0] <= '9':
		k.name = "digit_" + chord
	default:
		k.name = chord
	}
	symbol := logicalKey(M{"key": k.name})
	if k.name == "unidentified" {
		symbol = chord
	}
	if symbol == "space" {
		symbol = " "
	}
	if len(symbol) == 1 {
		k.base = rune(symbol[0])
		if k.mods&(ctrlMod|altMod|superMod) == 0 {
			k.text = symbol
			if k.mods&shiftMod != 0 {
				if i := strings.IndexByte(keyBases, symbol[0]); i >= 0 {
					k.text = string(keyShifted[i])
				} else {
					k.text = strings.ToUpper(symbol)
				}
			}
		}
	}
	return k, nil
}

func (k inputKey) event(action string) M {
	var mods []string
	for bit, name := range []string{"shift", "ctrl", "alt", "super"} {
		if k.mods&(1<<bit) != 0 {
			mods = append(mods, name)
		}
	}
	// Key-up has a position and base codepoint but no generated text.
	text, consumed := k.text, ""
	if action == "release" {
		text = ""
	}
	if text != "" && k.mods&shiftMod != 0 {
		consumed = "shift"
	}
	return M{"key": k.name, "action": action, "mods": strings.Join(mods, "+"),
		"unshifted_codepoint": float64(k.base), "text": text, "consumed_mods": consumed, "composing": false}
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
			raw := str(part, "key")
			k, e := parseInputKey(raw)
			if e != nil {
				return nil, fmt.Errorf("parts[%d]: key %q: %w", i, raw, e)
			}
			for _, action := range []string{"press", "release"} {
				data, e := b.ghost.encodeClientKey(k.event(action))
				if e != nil {
					return nil, e
				}
				buf = append(buf, data...)
			}
		default:
			return nil, fmt.Errorf("parts[%d]: expected text, paste or key", i)
		}
	}
	return buf, nil
}
