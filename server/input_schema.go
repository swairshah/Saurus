package main

import (
	"sort"
	"strings"
	"unicode"
)

// Named request shapes used in the public catalog. Keep nested definitions
// alongside the same field notation used for the top-level parameters.
var inputObjects = map[string]string{
	"host":          "id +label +endpoints:?[]string icon host_id added_from updated_at source",
	"server":        "+name +id",
	"context":       "session_id block_id client_id",
	"scope":         "session window",
	"script":        "name +source",
	"failure":       "+code +message",
	"file":          "+path token",
	"ticket":        "+creator_name +data_ref_id subprotocol",
	"initialWindow": "window_label layout:?object",
	"part":          "text:?string paste:?string key:?string",
	"selection":     "from:point to:point rectangle:boolean",
	"keyEvent":      "+key:keyCode +mods +consumed_mods +text +unshifted_codepoint:int32 +composing:boolean +action:press|release|repeat",
	"action":        "+name kind title description category keywords args:any repeats:boolean source",
	"keymap":        "+name bindings:?[]binding removals:?[]removal",
	"binding":       "+keys:?[]string +action args:any source mode",
	"removal":       "+keys:?[]string action mode",
}

func inputObject(spec []string) M {
	out := M{"type": "object", "additionalProperties": false}
	props := M{}
	var required []string
	for _, field := range spec {
		label, kind, typed := strings.Cut(field, ":")
		key, needed := strings.CutPrefix(label, "+")
		if needed {
			required = append(required, key)
		}
		if !typed {
			kind = "string"
		}
		props[key] = inputType(kind)
	}
	if len(props) > 0 {
		out["properties"] = props
	}
	if len(required) > 0 {
		out["required"] = required
	}
	return out
}

func inputType(kind string) M {
	if item, ok := strings.CutPrefix(kind, "?"); ok {
		s := inputType(item)
		s["type"] = []string{"null", str(s, "type")}
		return s
	}
	if item, ok := strings.CutPrefix(kind, "[]"); ok {
		return M{"type": "array", "items": inputType(item)}
	}
	if spec, ok := inputObjects[kind]; ok {
		return inputObject(strings.Fields(spec))
	}
	if strings.Contains(kind, "|") {
		return M{"type": "string", "enum": strings.Split(kind, "|")}
	}
	switch kind {
	case "any":
		return M{}
	case "object", "number", "integer", "boolean", "string":
		return M{"type": kind}
	case "unsigned":
		return M{"type": "integer", "minimum": 0}
	case "uint32":
		return M{"type": "integer", "minimum": 0, "maximum": 4294967295}
	case "int32":
		return M{"type": "integer", "minimum": -2147483648, "maximum": 2147483647}
	case "keyCode":
		return M{"type": "string", "enum": catalogKeyCodes()}
	case "event":
		s := inputObject(strings.Fields("+type payload:any"))
		delete(s, "additionalProperties")
		return s
	case "bounds":
		rectangle := inputObject(strings.Fields("+x:number +y:number +w:number +h:number"))
		delete(rectangle, "additionalProperties")
		return M{"anyOf": []M{
			{"type": "array", "items": inputType("number"), "minItems": 4, "maxItems": 4},
			rectangle,
		}}
	case "point":
		point := inputObject(strings.Fields("tag x:unsigned y:unsigned"))
		delete(point, "additionalProperties")
		return M{"type": []string{"null", "object", "string"}, "anyOf": []M{
			inputType("string"), point, {"type": "null"},
		}}
	default:
		panic("unknown catalog input type " + kind)
	}
}

// Wire events also describe standalone modifier keys. Shortcut syntax
// uses those as modifiers, so they aren't present in physicalCodes.
func catalogKeyCodes() []string {
	codes := strings.Fields("unidentified alt_left alt_right control_left control_right meta_left meta_right shift_left shift_right")
	for _, code := range physicalCodes {
		var name strings.Builder
		for i, r := range code {
			if i > 0 && (unicode.IsUpper(r) || unicode.IsDigit(r) && !strings.HasPrefix(code, "F")) {
				name.WriteByte('_')
			}
			name.WriteRune(unicode.ToLower(r))
		}
		codes = append(codes, name.String())
	}
	sort.Strings(codes)
	return codes
}
