package main

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"slices"
	"strings"
)

// Explicit JSON is already typed. Keep KEY=VALUE pairs until the action
// schema is known. A script can declare its schema while it loads.
type doArguments struct {
	object M
	pairs  []string
}

func readDoArguments(pairs []string, options map[string]string, stdin io.Reader) (doArguments, error) {
	value, supplied := options["--args"]
	if !supplied {
		return doArguments{pairs: pairs}, nil
	}
	if len(pairs) > 0 {
		return doArguments{}, fmt.Errorf("use --args or KEY=VALUE, not both")
	}
	var data []byte
	var err error
	source := "argument"
	switch {
	case value == "-":
		source = "stdin"
		data, err = io.ReadAll(stdin)
	case strings.HasPrefix(value, "@"):
		source = fmt.Sprintf("file %q", value[1:])
		data, err = os.ReadFile(value[1:])
	default:
		data = []byte(value)
	}
	if err != nil {
		return doArguments{}, fmt.Errorf("reading JSON from %s: %w", source, err)
	}
	if len(data) == 0 {
		if source == "argument" {
			return doArguments{}, fmt.Errorf("JSON argument must not be empty")
		}
		return doArguments{}, fmt.Errorf("JSON from %s must not be empty", source)
	}
	var raw any
	if json.Unmarshal(data, &raw) != nil {
		return doArguments{}, fmt.Errorf("invalid JSON in %s", source)
	}
	object, ok := raw.(M)
	if !ok {
		return doArguments{}, fmt.Errorf("JSON from %s must be an object", source)
	}
	return doArguments{object: object}, nil
}

func argumentNames(schema M) string {
	required := map[string]bool{}
	for _, k := range list(schema, "required") {
		if name, ok := k.(string); ok {
			required[name] = true
		}
	}
	var names, optional []string
	for _, name := range slices.Sorted(maps.Keys(obj(schema, "properties"))) {
		if required[name] {
			names = append(names, name)
		} else {
			optional = append(optional, name+"?")
		}
	}
	return strings.Join(append(names, optional...), ", ")
}

func (args doArguments) resolve(schema M) (M, error) {
	if args.object != nil {
		return args.object, nil
	}
	fields := obj(schema, "properties")
	values := M{}
	for _, pair := range args.pairs {
		name, raw, ok := strings.Cut(pair, "=")
		if !ok || name == "" {
			return nil, fmt.Errorf("argument %q must be written KEY=VALUE", pair)
		}
		if _, dup := values[name]; dup {
			return nil, fmt.Errorf("argument %q is given more than once", name)
		}
		if _, known := fields[name]; !known && len(fields) > 0 {
			return nil, fmt.Errorf("no argument named %q; the action takes %s", name, argumentNames(schema))
		}
		v, err := doValue(raw, str(obj(fields, name), "type"))
		if err != nil {
			return nil, fmt.Errorf("%s: %w", name, err)
		}
		values[name] = v
	}
	return values, nil
}

func doValue(raw, kind string) (any, error) {
	switch kind {
	case "string":
		return raw, nil
	case "boolean":
		switch strings.ToLower(raw) {
		case "true", "yes", "1":
			return true, nil
		case "false", "no", "0":
			return false, nil
		}
		return nil, fmt.Errorf("expected true or false, got %q", raw)
	}
	var decoded any
	err := json.Unmarshal([]byte(raw), &decoded)
	switch kind {
	case "integer", "number":
		if _, ok := decoded.(float64); !ok {
			return nil, fmt.Errorf("expected a number, got %q", raw)
		}
	case "array":
		if _, ok := decoded.([]any); !ok {
			return nil, fmt.Errorf("expected a JSON array, got %q", raw)
		}
	case "object":
		if _, ok := decoded.(M); !ok {
			return nil, fmt.Errorf("expected a JSON object, got %q", raw)
		}
	default:
		// Unquoted words and quoted strings are literal shell input. Only
		// exact true, false and null tokens are special.
		switch decoded.(type) {
		case float64, []any, M:
		default:
			if err != nil || (raw != "true" && raw != "false" && raw != "null") {
				return raw, nil
			}
		}
	}
	return decoded, nil
}
