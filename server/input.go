package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"math"
	"strconv"
	"strings"
)

// Rex accepts named actions and their zero-based wire values. Only an
// omitted action defaults to the first one. Unknown actions produce no
// input, so a new client action can never turn into a stray key press.
func inputAction(p M, names ...string) (string, error) {
	raw, present := p["action"]
	if !present {
		return names[0], nil
	}
	var index int
	switch v := raw.(type) {
	case string:
		for _, name := range names {
			if v == name {
				return name, nil
			}
		}
		if v == "" || (v[0] != '-' && (v[0] < '0' || v[0] > '9')) || !json.Valid([]byte(v)) {
			return "", nil
		}
		n, err := strconv.Atoi(v)
		if err != nil {
			return "", badRequest("expected an integer action")
		}
		index = n
	case float64:
		if float64(int(v)) != v {
			return "", badRequest("expected an integer action")
		}
		index = int(v)
	case int:
		index = v
	default:
		return "", badRequest("expected an action name or integer")
	}
	if index < 0 || index >= len(names) {
		return "", nil
	}
	return names[index], nil
}

// Decode before Lua shortcut dispatch as well as PTY encoding. Some input
// methods provide text or an unshifted codepoint without a physical key.
func decodeKeyEvent(input M) (M, error) {
	if input == nil {
		return nil, badRequest("key is required")
	}
	for _, field := range []string{"key", "text", "mods", "consumed_mods"} {
		if _, ok := input[field].(string); !ok && input[field] != nil {
			return nil, badRequest("expected a string for " + field)
		}
	}
	if _, ok := input["composing"].(bool); !ok && input["composing"] != nil {
		return nil, badRequest("expected a boolean for composing")
	}
	if raw := input["unshifted_codepoint"]; raw != nil {
		n, ok := raw.(float64)
		if !ok || n < math.MinInt32 || n > math.MaxInt32 || n != math.Trunc(n) {
			return nil, badRequest("expected an int32 for unshifted_codepoint")
		}
	}
	action, err := inputAction(input, "press", "release", "repeat")
	if err != nil || action == "" {
		return nil, err
	}
	if input["action"] != action || input["key"] == nil {
		input = maps.Clone(input)
		input["action"] = action
		input["key"] = str(input, "key")
	}
	return input, nil
}

// Each session has one selected pane. Keep that selection separate from
// explicit client focus events: a layout refresh must not undo a focus-out
// from a viewer that just lost its key window.
func (b *Block) syncLayoutFocus(focused bool) {
	out := !focused
	if b.layoutFocusOut != out {
		// An exited or backpressured PTY must not prevent a layout edit.
		if b.setFocusOut(out) == nil {
			b.layoutFocusOut = out
		}
	}
}

func (b *Block) setFocusOut(out bool) error {
	if b.focusOut == out {
		return nil
	}
	if b.ghost != nil {
		if enabled, _ := b.ghost.mode(1004); enabled {
			seq := "\x1b[I"
			if out {
				seq = "\x1b[O"
			}
			if err := b.write([]byte(seq)); err != nil {
				return err
			}
		}
	}
	b.focusOut = out
	return nil
}

// block.event acknowledges delivery without the byte count of terminal.write.
// Focus starts inside the terminal and only transitions are reported to the PTY.
func (d *Server) terminalEvent(peer *Peer, b *Block, event M) error {
	payload := obj(event, "payload")
	if _, ok := event["payload"].(M); !ok && event["payload"] != nil {
		return badRequest("expected an event payload object")
	}
	var data []byte
	var err error
	switch kind := str(event, "type"); kind {
	case "key":
		key, e := decodeKeyEvent(payload)
		if e != nil || key == nil {
			return e
		}
		data, err = b.ghost.encodeClientKey(key)
	case "paste":
		if _, ok := payload["text"].(string); !ok && payload["text"] != nil {
			return badRequest("expected paste text")
		}
		data, err = b.ghost.paste(str(payload, "text"))
	case "focus":
		action, e := inputAction(payload, "in", "out")
		if e != nil || action == "" {
			return e
		}
		return b.setFocusOut(action == "out")
	case "mouse", "wheel":
		return b.pointerEvent(kind, payload, &peer.pointer, d.terminalEvents(b))
	default:
		return badRequest(fmt.Sprintf("event type %q is not supported by this server", kind))
	}
	if err != nil || len(data) == 0 {
		return err
	}
	if str(event, "type") == "key" {
		return peer.followInput(b, len(data), b.writeKey(data))
	}
	return peer.followInput(b, len(data), b.write(data))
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
