package main

import (
	"fmt"
	"math"
	"slices"
	"strings"

	"github.com/google/uuid"
	lua "github.com/yuin/gopher-lua"
)

// Read the command directly from Lua. Turning the options into JSON first
// loses numeric keys, tries to encode callbacks and traverses ignored fields.
type execRequest struct {
	argv      []string
	opts      M
	callbacks map[string]*lua.LFunction
}

func execArguments(value lua.LValue) ([]string, error) {
	t, ok := value.(*lua.LTable)
	if !ok {
		return nil, fmt.Errorf("argv must be a table of strings, got %s", value.Type())
	}
	n, count := t.Len(), 0
	t.ForEach(func(_, _ lua.LValue) { count++ })
	if count != n {
		return nil, fmt.Errorf("argv must be a list of strings, not a table with names")
	}
	if n == 0 {
		return nil, fmt.Errorf("argv is empty, but it needs at least the program to run")
	}
	argv := make([]string, n)
	for i := range argv {
		arg := t.RawGetInt(i + 1)
		if arg == lua.LNil {
			return nil, fmt.Errorf("argv must be a list of strings, not a table with names")
		}
		if !lua.LVCanConvToString(arg) {
			return nil, fmt.Errorf("argv item %d must be a string, got %s", i+1, arg.Type())
		}
		argv[i] = arg.String()
	}
	if argv[0] == "" {
		return nil, fmt.Errorf("argv item 1 is empty, but it names the program to run")
	}
	return argv, nil
}

func execEnvironment(value lua.LValue) (M, error) {
	t, ok := value.(*lua.LTable)
	if !ok {
		return nil, fmt.Errorf("env must be a table, got %s", value.Type())
	}
	result := M{}
	var err error
	t.ForEach(func(k, v lua.LValue) {
		if err != nil {
			return
		}
		name := k.String()
		switch {
		case k.Type() != lua.LTString || name == "" || strings.ContainsAny(name, "=\x00"):
			err = fmt.Errorf("env key %s must be a variable name", name)
		case v == lua.LFalse:
			result[name] = false
		case v == lua.LTrue:
			err = fmt.Errorf("env %s must be a string, or false to unset it", name)
		case lua.LVCanConvToString(v):
			result[name] = v.String()
		default:
			err = fmt.Errorf("env %s must be a string, got %s", name, v.Type())
		}
	})
	return result, err
}

func execBlock(value lua.LValue) (string, error) {
	if handle, ok := value.(*lua.LTable); ok {
		value = handle.RawGetString("id")
	}
	if value.Type() != lua.LTString {
		return "", fmt.Errorf("block must be a block ID or a table with an id field, got %s", value.Type())
	}
	return parseBlockID(value.String())
}

func parseBlockID(value string) (string, error) {
	raw, ok := strings.CutPrefix(value, "block:")
	if !ok {
		return "", fmt.Errorf("block: block ID must start with \"block:\": %q", value)
	}
	id, err := uuid.Parse(raw)
	if err != nil {
		return "", fmt.Errorf("block: invalid block ID UUID: invalid uuid")
	}
	return "block:" + id.String(), nil
}

func (req *execRequest) option(name string, v lua.LValue, async bool) error {
	switch name {
	case "cwd":
		if v.Type() != lua.LTString {
			return fmt.Errorf("cwd must be a string, got %s", v.Type())
		}
		req.opts[name] = v.String()
	case "env":
		env, err := execEnvironment(v)
		if err != nil {
			return err
		}
		req.opts[name] = env
	case "clear_env", "detach", "interactive":
		if v.Type() != lua.LTBool {
			return fmt.Errorf("%s must be a boolean, got %s", name, v.Type())
		}
		if name == "detach" && v == lua.LTrue && !async {
			return fmt.Errorf("detach = true needs rex.exec.start, because rex.exec waits for the command")
		}
		req.opts[name] = v == lua.LTrue
	case "timeout", "max_bytes":
		number, ok := v.(lua.LNumber)
		if !ok {
			return fmt.Errorf("%s must be a number, got %s", name, v.Type())
		}
		n := float64(number)
		if name == "timeout" && !(n > 0) {
			return fmt.Errorf("timeout must be more than zero, got %s", strings.ToLower(v.String()))
		}
		if name == "max_bytes" && (n < 1 || n > math.MaxInt32 || math.Trunc(n) != n) {
			return fmt.Errorf("max_bytes must be a whole number from 1 to 2147483647, got %s", v.String())
		}
		req.opts[name] = n
	case "stdin":
		switch s := v.(type) {
		case lua.LBool:
			if bool(s) && !async {
				return fmt.Errorf("stdin = true needs rex.exec.start, which can write to it")
			}
			req.opts[name] = bool(s)
		case lua.LString:
			req.opts[name] = string(s)
		default:
			return fmt.Errorf("stdin must be a string or true, got %s", v.Type())
		}
	case "stdout", "stderr":
		switch s := v.(type) {
		case lua.LBool:
			req.opts[name] = bool(s)
		case *lua.LFunction:
			if !async {
				return fmt.Errorf("%s = function needs rex.exec.start, because rex.exec returns the output only when the command exits", name)
			}
			req.callbacks[name] = s
		default:
			return fmt.Errorf("%s must be true, false or a function, got %s", name, v.Type())
		}
	case "block":
		bid, err := execBlock(v)
		if err != nil {
			return err
		}
		req.opts[name] = bid
	}
	return nil
}

func (r *Runtime) readExec(L *lua.LState, async, session bool) (execRequest, error) {
	name := "rex.exec"
	fields := []string{"cwd", "env", "clear_env", "stdin", "stdout", "stderr", "detach", "timeout"}
	if session {
		name = "rex.exec.session"
		fields = []string{"cwd", "env", "block", "interactive", "timeout", "max_bytes"}
	}
	req := execRequest{opts: M{}, callbacks: map[string]*lua.LFunction{}}
	argv, err := execArguments(L.Get(1))
	if err != nil {
		return req, fmt.Errorf("%s: %w", name, err)
	}
	req.argv = argv
	if session {
		req.opts["session_id"] = L.OptString(4, "")
	}
	if L.Get(2) == lua.LNil {
		return req, nil
	}
	options, ok := L.Get(2).(*lua.LTable)
	if !ok {
		return req, fmt.Errorf("%s: options must be a table, got %s", name, L.Get(2).Type())
	}
	for _, key := range fields {
		if v := options.RawGetString(key); v != lua.LNil {
			if err := req.option(key, v, async); err != nil {
				return req, fmt.Errorf("%s: %w", name, err)
			}
		}
	}
	var ignored []string
	options.ForEach(func(k, _ lua.LValue) {
		if !slices.Contains(fields, k.String()) {
			ignored = append(ignored, k.String())
		}
	})
	slices.Sort(ignored)
	for _, field := range ignored {
		r.reportDiagnostic("warning", L.OptString(3, "init.lua"), fmt.Sprintf("%s: option %q is not supported by this version of Saurus and was ignored", name, field), "")
	}
	return req, nil
}
