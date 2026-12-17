package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// Snapshot the argument table when it is queued. Lua code can reuse or
// mutate it before the action returns, even while a prompt is suspended.
func luaQueueItem(L *lua.LState) int {
	switch L.Get(1).Type() {
	case lua.LTString, lua.LTNumber:
	default:
		return push(L, nil, fmt.Errorf("bad argument #1 to queue (string expected, got %s)", L.Get(1).Type()))
	}
	name := L.CheckString(1)
	if strings.TrimSpace(name) == "" {
		return push(L, nil, fmt.Errorf("rex.client.queue: action name is required"))
	}
	item := M{"action": name}
	if args := L.Get(2); args != lua.LNil {
		if args.Type() != lua.LTTable {
			return push(L, nil, fmt.Errorf("rex.client.queue: expected a table, got %s", args.Type()))
		}
		item["args"] = fromLua(args, 0)
	}
	return push(L, item, nil)
}

// Validate the constructor arguments at the caller's Lua source line.
// Layout nodes still refer to the original tables until the session RPC.
func luaLayoutBlock(L *lua.LState) int {
	spec := L.CheckTable(1)
	node := L.NewTable()
	node.RawSetString("block", spec)
	L.Push(node)
	return 1
}

// Keep tables inside the VM for local calls. Converting through JSON here
// would lose handle identity and any changes made to the argument table.
func (r *Runtime) invokeAction(L *lua.LState) int {
	name := L.CheckString(1)
	args := L.Get(2)
	if args == lua.LNil {
		args = L.NewTable()
	} else if args.Type() != lua.LTTable {
		return push(L, nil, fmt.Errorf("args must be a table, got %s", args.Type()))
	}
	L.Push(r.api.RawGetString("_nested_action"))
	L.Push(lua.LString(name))
	L.Push(args)
	L.Call(2, 2)
	return 2
}

func luaLayoutSplit(direction string) lua.LGFunction {
	return func(L *lua.LState) int {
		ratio := L.CheckNumber(1)
		before, after := L.CheckTable(2), L.CheckTable(3)
		split := L.NewTable()
		split.RawSetString("direction", lua.LString(direction))
		split.RawSetString("ratio", ratio)
		split.RawSetString("before", before)
		split.RawSetString("after", after)
		node := L.NewTable()
		node.RawSetString("split", split)
		L.Push(node)
		return 1
	}
}

// rex.json.encode returns nil and an error on conversion failures. Other
// API calls turn the same conversion failures into Lua errors.
func encodeLua(L *lua.LState) (n int) {
	defer func() {
		if reason := recover(); reason != nil {
			n = push(L, nil, fmt.Errorf("rex.json.encode: %v", reason))
		}
	}()
	v := fromLua(L.Get(1), 0)
	var buf []byte
	var err error
	if flag(table(L, 2), "indent", false) {
		buf, err = json.MarshalIndent(v, "", "  ")
	} else {
		buf, err = json.Marshal(v)
	}
	return push(L, string(buf), err)
}

func logLua(L *lua.LState) int {
	level := slog.LevelInfo
	start := 1
	if L.GetTop() > 1 {
		name := L.CheckString(1)
		value, ok := map[string]slog.Level{"info": slog.LevelInfo, "warn": slog.LevelWarn, "debug": slog.LevelDebug, "error": slog.LevelError}[name]
		if !ok {
			L.RaiseError("rex.log: expected debug, info, warn or error, got %q", name)
			return 0
		}
		level = value
		start = 2
	}
	var fields []string
	for i := start; i <= L.GetTop(); i++ {
		fields = append(fields, L.ToStringMeta(L.Get(i)).String())
	}
	slog.Log(context.Background(), level, strings.Join(fields, "\t"))
	return 0
}

func (r *Runtime) diagnostic(L *lua.LState) int {
	r.reportDiagnostic(L.CheckString(1), L.CheckString(2), L.CheckString(3), L.OptString(4, ""))
	return 0
}

func (r *Runtime) reportDiagnostic(severity, source, message, mode string) {
	if r.scriptMode {
		r.scriptLog(fmt.Sprintf("%s %s: %s", severity, source, message))
	} else if r.peer == nil {
		item := M{"source": source, "severity": severity, "message": message}
		if mode != "" {
			item["mode"] = mode
		}
		r.diagnostics = append(r.diagnostics, item)
	} else {
		slog.Warn(message, "source", source)
	}
}

func (r *Runtime) scriptLog(msg string) {
	if r.public != nil {
		fmt.Fprintln(os.Stderr, msg)
	} else if r.scriptCaller != nil {
		r.scriptCaller.send(encoded(M{"type": "log", "stderr": true, "message": msg}))
	}
}

func hasErrors(diagnostics []M) bool {
	for _, d := range diagnostics {
		if str(d, "severity") == "error" {
			return true
		}
	}
	return false
}
