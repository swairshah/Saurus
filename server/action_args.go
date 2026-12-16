package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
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
		name := str(row, "name")
		raw := row["args"]
		if raw == nil {
			p.validators[name] = nil
			continue
		}
		p.validators[name] = &actionValidator{sync.OnceValues(func() (*jsonschema.Resolved, error) {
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
}

var actionTypeError = regexp.MustCompile(` has type "([^"]+)", want "([^"]+)"$`)

func (v *actionValidator) validate(args M) error {
	schema, err := v.resolve()
	if err != nil {
		return errors.New("invalid client argument schema")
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
	if required, ok := strings.CutPrefix(msg, "required: missing properties: ["); ok {
		return fmt.Errorf("missing required property %s", strings.TrimSuffix(required, "]"))
	}
	if field != "" {
		if types := actionTypeError.FindStringSubmatch(msg); types != nil {
			return fmt.Errorf("%q must be %s, not %s", field, types[2], types[1])
		}
		return fmt.Errorf("property %q: %w", field, err)
	}
	return err
}
