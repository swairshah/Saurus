package main

import (
	"fmt"
	"testing"
)

// Run these fixtures against the native and portable encoders. Each case
// changes the mode through the PTY parser, as an application would.
func TestKeyboardProtocolInput(t *testing.T) {
	b, write := keyboardTerminal(t)
	for _, tc := range []struct {
		flags                         int
		chord, press, repeat, release string
	}{
		{0, "ctrl+s", "\x13", "\x13", ""},
		{0, "ctrl+i", "", "", ""},
		{0, "ctrl+m", "", "", ""},
		{0, "ctrl+alt+[Comma]", "\x1b,", "\x1b,", ""},
		{0, "shift+f3", "\x1b[13;2~", "\x1b[13;2~", ""},
		{0, "ctrl+[Numpad1]", "1", "1", ""},
		{1, "ctrl+i", "\x1b[105;5u", "\x1b[105;5u", ""},
		{1, "shift+a", "A", "A", ""},
		{2, "up", "\x1b[1;1:1A", "\x1b[1;1:2A", "\x1b[1;1:3A"},
		{2, "enter", "\r", "\r", ""},
		{4, "[Numpad1]", "\x1b[57400::49u", "\x1b[57400::49u", ""},
		{8, "tab", "\x1b[9u", "\x1b[9u", ""},
		{16, "shift+a", "A", "A", ""},
		{31, "ctrl+[NumpadEnter]", "\x1b[57414;5u", "\x1b[57414;5:2u", "\x1b[57414;5:3u"},
		{31, "shift+a", "\x1b[97:65;2;65u", "\x1b[97:65;2:2;65u", "\x1b[97;2:3u"},
		{31, "shift+f3", "\x1b[13;2~", "\x1b[13;2:2~", "\x1b[13;2:3~"},
	} {
		write(fmt.Sprintf("\x1b[=%du", tc.flags))
		k, err := parseInputKey(tc.chord)
		if err != nil {
			t.Fatal(err)
		}
		for i, action := range []string{"press", "repeat", "release"} {
			want := []string{tc.press, tc.repeat, tc.release}[i]
			got, err := b.ghost.encodeClientKey(k.event(action))
			if err != nil || string(got) != want {
				t.Errorf("flags %d %s %s = %q, want %q (%v)", tc.flags, tc.chord, action, got, want, err)
			}
		}
		// Direct input sends press and release together, without a repeat.
		got, err := b.encodeParts(M{"parts": []any{M{"key": tc.chord}}})
		if err != nil || string(got) != tc.press+tc.release {
			t.Errorf("flags %d direct %s = %q (%v)", tc.flags, tc.chord, got, err)
		}
	}
}

func TestKeyboardLayoutInput(t *testing.T) {
	b, write := keyboardTerminal(t)
	for _, tc := range []struct {
		name, mods, consumed, text string
		base                       rune
		legacy, kitty              string
	}{
		{"key_y", "ctrl", "", "", 'a', "\x19", "\x1b[97::121;5u"},
		{"key_y", "shift", "shift", "A", 'a', "A", "\x1b[97:65:121;2;65u"},
		{"key_y", "shift", "", "a界", 'a', "a界", "\x1b[97;2;97:30028u"},
		{"key_b", "alt", "alt", "∫", 'b', "∫", "\x1b[98;;8747u"},
		{"key_b", "alt", "", "∫", 'b', "\x1bb", "\x1b[98;3u"},
		{"key_b", "shift+alt", "shift", "B", 'b', "\x1bB", "\x1b[98:66;4u"},
		{"key_z", "super", "", "z", 'z', "", "\x1b[122;9u"},
		{"key_a", "ctrl+shift", "shift", "A", 'a', "\x1b[97;6u", "\x1b[97:65;6u"},
		{"key_a", "caps_lock", "", "A", 'a', "A", "\x1b[97;65;65u"},
		{"control_left", "ctrl", "", "", 0, "", "\x1b[57442;5u"},
		{"unidentified", "", "", "🙂", 0, "🙂", "🙂"},
	} {
		event := M{"key": tc.name, "action": "press", "mods": tc.mods, "consumed_mods": tc.consumed,
			"text": tc.text, "unshifted_codepoint": float64(tc.base)}
		for flags, want := range map[int]string{0: tc.legacy, 31: tc.kitty} {
			write(fmt.Sprintf("\x1b[=%du", flags))
			got, err := b.ghost.encodeClientKey(event)
			if err != nil || string(got) != want {
				t.Errorf("flags %d %v = %q, want %q (%v)", flags, event, got, want, err)
			}
		}
	}
}

func TestLegacyKeyModes(t *testing.T) {
	b, write := keyboardTerminal(t)
	for _, tc := range []struct{ sequence, chord, want string }{
		{"\x1b=", "ctrl+[Numpad1]", "1"},
		{"\x1b[?1035l", "ctrl+[Numpad1]", "\x1bO5q"},
		{"", "[NumpadAdd]", "\x1bOk"},
		{"\x1b>", "[NumpadAdd]", "+"},
		{"\x1b[?67h", "backspace", "\x08"},
		{"", "ctrl+backspace", "\x7f"},
		{"\x1b[?1036l", "alt+g", ""},
		{"\x1b[?1036h", "alt+g", "\x1bg"},
		{"\x1b[>4;2m", "alt+enter", "\x1b[27;3;13~"},
		{"", "shift+tab", "\x1b[27;2;9~"},
		{"", "shift+a", "\x1b[27;2;65~"},
		{"", "shift+1", "!"},
		{"", "ctrl+shift+backspace", "\x1b[27;6;127~"},
		{"\x1b[>31u", "shift+a", "\x1b[97:65;2;65u\x1b[97;2:3u"},
		{"\x1b[<u", "shift+a", "\x1b[27;2;65~"},
		{"\x1b[?1049h", "shift+a", "\x1b[27;2;65~"},
		{"\x1b[?1049l\x1b[>4n", "shift+a", "A"},
		{"\x1b[>4;2m\x1b[!p", "shift+a", "A"},
		{"\x1b[>4;2m\x1b[>4;1m", "shift+a", "A"},
	} {
		write(tc.sequence)
		got, err := b.encodeParts(M{"parts": []any{M{"key": tc.chord}}})
		if err != nil || string(got) != tc.want {
			t.Errorf("%q %s = %q, want %q (%v)", tc.sequence, tc.chord, got, tc.want, err)
		}
	}
}
