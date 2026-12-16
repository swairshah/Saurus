package main

import (
	"sort"
	"strings"
	"unicode"
)

// Named shapes used in the public catalog. Keep nested definitions
// alongside the same field notation used for the top-level parameters.
var catalogObjects = map[string]string{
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

func catalogObject(spec []string) M {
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
		props[key] = catalogType(kind)
	}
	if len(props) > 0 {
		out["properties"] = props
	}
	if len(required) > 0 {
		out["required"] = required
	}
	return out
}

func catalogType(kind string) M {
	if item, ok := strings.CutPrefix(kind, "?"); ok {
		s := catalogType(item)
		s["type"] = []string{"null", str(s, "type")}
		return s
	}
	if item, ok := strings.CutPrefix(kind, "[]"); ok {
		return M{"type": "array", "items": catalogType(item)}
	}
	if spec, ok := catalogObjects[kind]; ok {
		schema := catalogObject(strings.Fields(spec))
		switch kind {
		case "selection":
			describeFields(schema, map[string]string{
				"from": "First cell of the selection.", "to": "Last cell of the selection.",
				"rectangle": "Select the same column range on every row.",
			})
		case "part":
			describeFields(schema, map[string]string{
				"key": "Key name with optional modifiers.", "text": "Text to type.",
				"paste": "Text to paste using the terminal's current paste mode.",
			})
		}
		return schema
	}
	if spec, ok := responseObjects[kind]; ok {
		return catalogObject(strings.Fields(spec))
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
	case "uint8":
		return M{"type": "integer", "minimum": 0, "maximum": 255}
	case "uint16":
		return M{"type": "integer", "minimum": 0, "maximum": 65535}
	case "uint32":
		return M{"type": "integer", "minimum": 0, "maximum": 4294967295}
	case "int32":
		return M{"type": "integer", "minimum": -2147483648, "maximum": 2147483647}
	case "keyCode":
		return M{"type": "string", "enum": catalogKeyCodes()}
	case "timestamp":
		return M{"type": "string", "format": "date-time"}
	case "events":
		return M{"type": "object", "additionalProperties": true}
	case "methods":
		return M{"type": "object", "additionalProperties": catalogType("method")}
	case "rectangle":
		return M{"type": "array", "items": catalogType("number"), "minItems": 4, "maxItems": 4}
	case "layoutNode":
		node := catalogObject(strings.Fields("+rect:rectangle block_id:?string split:?splitNode"))
		delete(node, "additionalProperties")
		node["$anchor"] = "view-layout-node"
		return node
	case "splitNode":
		split := catalogObject(strings.Fields("+split_id:?string +direction:horizontal|vertical +ratio:number +before:nodeRef +after:nodeRef"))
		delete(split, "additionalProperties")
		return split
	case "nodeRef":
		return M{"$ref": "#view-layout-node"}
	case "event":
		s := catalogObject(strings.Fields("+type payload:any"))
		delete(s, "additionalProperties")
		return s
	case "bounds":
		rectangle := catalogObject(strings.Fields("+x:number +y:number +w:number +h:number"))
		delete(rectangle, "additionalProperties")
		return M{"anyOf": []M{
			catalogType("rectangle"),
			rectangle,
		}}
	case "point":
		point := catalogObject(strings.Fields("tag x:unsigned y:unsigned"))
		delete(point, "additionalProperties")
		describeFields(point, map[string]string{
			"tag": "Coordinate space of the cell, one of active, history or screen.",
			"x":   "Zero-based column.", "y": "Zero-based row in the selected space.",
		})
		return M{"type": []string{"null", "string", "object"}, "anyOf": []M{
			{"type": "string", "description": "Use cursor for the current cursor position."}, point, {"type": "null"},
		}}
	default:
		panic("unknown catalog type " + kind)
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
