package main

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

var keySymbols = map[string]string{
	"backquote": "`", "backslash": "\\", "bracket_left": "[", "bracket_right": "]",
	"comma": ",", "equal": "=", "minus": "-", "period": ".", "quote": "'",
	"semicolon": ";", "slash": "/", "escape": "esc", "page_up": "pageup", "page_down": "pagedown",
}

// Text may contain control sequences or be empty for a modified key. Use the
// layout's unshifted code point for logical bindings and keep key for [KeyX].
func logicalKey(input M) string {
	name := str(input, "key")
	point := num(input, "unshifted_codepoint", 0)
	if point > 0 && point <= utf8.MaxRune {
		r := rune(point)
		if unicode.IsPrint(r) && utf8.ValidRune(r) && r != ' ' {
			return string(unicode.ToLower(r))
		}
	}
	return keySymbol(name)
}

func keySymbol(name string) string {
	if result, ok := keySymbols[name]; ok {
		return result
	}
	for _, prefix := range []string{"arrow_", "key_", "digit_"} {
		if key, ok := strings.CutPrefix(name, prefix); ok {
			return key
		}
	}
	return name
}

// KeyboardEvent.code uses CamelCase. The event schema uses snake_case.
func physicalKeyName(code string) string {
	var name strings.Builder
	for i, r := range code {
		if i > 0 && (unicode.IsUpper(r) || unicode.IsDigit(r) && !strings.HasPrefix(code, "F")) {
			name.WriteByte('_')
		}
		name.WriteRune(unicode.ToLower(r))
	}

	return name.String()
}
