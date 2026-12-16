package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"

	"github.com/google/jsonschema-go/jsonschema"
)

// A keymap replacement also replaces the validators. Most advertised commands
// are never invoked remotely, so resolve each schema only on its first call.
type actionValidator struct {
	resolve func() (*jsonschema.Resolved, error)
}

func (p *Peer) offerActions(rows []M) {
	p.offered = rows
	p.validators = make(map[string]*actionValidator, len(rows))
	for _, row := range rows {
		p.validators[str(row, "name")] = newActionValidator(row["args"])
	}
}

func newActionValidator(raw any) *actionValidator {
	if raw == nil {
		return nil
	}
	return &actionValidator{sync.OnceValues(func() (*jsonschema.Resolved, error) {
		data, err := json.Marshal(raw)
		if err != nil {
			return nil, err
		}
		var schema jsonschema.Schema
		if err := json.Unmarshal(data, &schema); err != nil {
			return nil, err
		}
		// The default resolver only allows references within this schema.
		return schema.Resolve(nil)
	})}
}

// Load server-owned schemas once per configuration. A malformed schema
// disables argument checks for that action, without dropping the action.
func (r *Runtime) bindingValidators() map[string]*actionValidator {
	checks := map[string]*actionValidator{}
	for _, entry := range asMaps(r.keys, "actions") {
		name := str(entry, "name")
		spec := obj(obj(r.meta, "actions"), name)
		v := newActionValidator(spec["args"])
		if v == nil {
			continue
		}
		if _, err := v.resolve(); err != nil {
			r.diagnostics = append(r.diagnostics, M{
				"severity": "warning", "source": entry["source"], "action": name,
				"message": fmt.Sprintf("action %q: bindings to this action are not checked, because its args schema is invalid: %v", name, err),
			})
			continue
		}
		checks[name] = v
	}
	return checks
}

var actionTypeError = regexp.MustCompile(` has type "([^"]+)", want "([^"]+)"$`)
var quotedField = regexp.MustCompile(`"(?:[^"\\]|\\.)*"`)

func (v *actionValidator) validate(args any) error {
	schema, err := v.resolve()
	if err != nil {
		return errors.New("invalid client argument schema")
	}
	if args == nil {
		args = M{}
	}
	err = schema.Validate(args)
	if err == nil {
		return nil
	}

	// Present field names, without including a caller's input in type errors.
	var field string
	for cause := errors.Unwrap(err); cause != nil; cause = errors.Unwrap(err) {
		if path, ok := strings.CutPrefix(err.Error(), "validating /properties/"); ok {
			path, _, _ = strings.Cut(path, ": ")
			field = strings.ReplaceAll(path, "/properties/", ".")
		}
		err = cause
	}
	msg := err.Error()
	for _, item := range []struct{ prefix, reason string }{
		{"required: missing properties: [", "missing required"},
		{"unexpected additional properties [", "unknown"},
	} {
		if names, ok := strings.CutPrefix(msg, item.prefix); ok {
			properties := quotedField.FindAllString(names, -1)
			if len(properties) == 1 {
				return fmt.Errorf("%s property %s", item.reason, properties[0])
			}
			slices.Sort(properties)
			return fmt.Errorf("%s properties %s", item.reason, strings.Join(properties, ", "))
		}
	}
	if field != "" {
		if types := actionTypeError.FindStringSubmatch(msg); types != nil {
			return fmt.Errorf("%q must be %s, not %s", field, types[2], types[1])
		}
		return fmt.Errorf("property %q: %w", field, err)
	}
	if types := actionTypeError.FindStringSubmatch(msg); types != nil {
		return fmt.Errorf("arguments must be %s, not %s", types[2], types[1])
	}
	return err
}
