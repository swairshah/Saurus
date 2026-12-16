package main

import (
	"fmt"
	"strings"

	"github.com/google/uuid"
	lua "github.com/yuin/gopher-lua"
)

// Validate and copy the declaration while Lua is still on its source line.
// A bad field (even a function or a cyclic table) must never reach _metadata
// and prevent unrelated hosts, actions and settings from reloading.
func (r *Runtime) declareHost(L *lua.LState) int {
	if !r.loading {
		L.RaiseError("rex.host: only available while the file loads")
		return 0
	}
	at := L.CheckString(2)
	t, ok := L.Get(1).(*lua.LTable)
	var message string
	if !ok {
		message = fmt.Sprintf("rex.host: expected a table, got %s, so no host was declared", L.Get(1).Type())
	} else {
		h, err := readLuaHost(t)
		if err == nil {
			h["source"] = at
			return push(L, h, nil)
		}
		message = "rex.host: " + err.Error() + ", so this host is ignored"
	}
	warning := M{"severity": "warning", "source": at, "message": message}
	r.diagnostics = append(r.diagnostics, warning)
	r.hostWarnings = append(r.hostWarnings, warning)
	return 0
}

func readLuaHost(t *lua.LTable) (M, error) {
	var unknown string
	found := false
	t.ForEach(func(k, _ lua.LValue) {
		name := k.String()
		switch name {
		case "id", "label", "icon", "endpoint", "endpoints":
		default:
			// The Lua table may enumerate keys in a different order on reload.
			if !found || name < unknown {
				unknown, found = name, true
			}
		}
	})
	if found {
		return nil, fmt.Errorf("unknown member %q", unknown)
	}
	h := M{}
	for _, name := range []string{"label", "endpoint", "endpoints", "icon", "id"} {
		v := t.RawGetString(name)
		if v == lua.LNil {
			if name == "label" || name == "endpoints" && h["endpoints"] == nil {
				return nil, fmt.Errorf("member %q is required", name)
			}
			continue
		}
		if name == "endpoints" {
			if h[name] != nil {
				return nil, fmt.Errorf(`set "endpoint" or "endpoints", not both`)
			}
			addresses, err := luaHostEndpoints(v)
			if err != nil {
				return nil, err
			}
			h[name] = addresses
			continue
		}
		if v.Type() != lua.LTString {
			return nil, fmt.Errorf("member %q must be a string, got %s", name, v.Type())
		}
		value := v.String()
		switch name {
		case "endpoint":
			h["endpoints"] = []any{value}
		case "id":
			raw, ok := strings.CutPrefix(value, "host:")
			if !ok {
				return nil, fmt.Errorf(`member "id": host ID must start with "host:": %q`, value)
			}
			id, err := uuid.Parse(raw)
			if err != nil {
				return nil, fmt.Errorf(`member "id": invalid host ID UUID: invalid uuid`)
			}
			h[name] = "host:" + id.String()
		default:
			if name != "icon" || value != "" {
				h[name] = value
			}
		}
	}
	return h, nil
}

func luaHostEndpoints(v lua.LValue) ([]any, error) {
	t, ok := v.(*lua.LTable)
	if !ok {
		return nil, fmt.Errorf(`member "endpoints" must be a list of strings, got %s`, v.Type())
	}
	count := 0
	t.ForEach(func(_, _ lua.LValue) { count++ })
	if count == 0 {
		return nil, fmt.Errorf(`member "endpoints" is empty, but a host needs at least one endpoint`)
	}
	addresses := make([]any, count)
	for i := range addresses {
		entry := t.RawGetInt(i + 1)
		if entry == lua.LNil {
			return nil, fmt.Errorf(`member "endpoints" must be a list of strings, not a table with names`)
		}
		if entry.Type() != lua.LTString {
			return nil, fmt.Errorf(`member "endpoints" item %d must be a string, got %s`, i+1, entry.Type())
		}
		addresses[i] = entry.String()
	}
	return addresses, nil
}
