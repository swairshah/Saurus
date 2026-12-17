package main

import (
	"encoding/json"
	"fmt"
	"strings"

	lua "github.com/yuin/gopher-lua"
)

// A handle can outlive the action that created it. Keep the destination,
// never the caller's stack or connection. Each use goes through the current
// action's routes, even if the user has since changed focus.
type luaBlock struct {
	id, session, server, creator string
}

func asLuaBlock(v lua.LValue) *luaBlock {
	if u, ok := v.(*lua.LUserData); ok {
		h, _ := u.Value.(*luaBlock)
		return h
	}
	return nil
}

// Lua supplies the public RPC arguments. Running them through the CLI
// resolver would attach to other sessions, fill in missing targets and
// change the response (for example, adding a focused block to a split).
func (r *Runtime) luaRPC(L *lua.LState, server, method string, args M) (any, error) {
	if server != "" {
		return r.routedCall(L, server, method, args)
	}
	switch method {
	case "client.action", "client.key", "client.set_script", "lua.run", "server.config_reload":
		return nil, fmt.Errorf("recursive %s", method)
	}
	// Configured actions can run on a native desktop connection and scripts
	// can start without a session. Neither uses CLI shorthand.
	if err := validateControlTarget(method, args); err != nil {
		return nil, err
	}
	if r.public != nil {
		return r.public.call(method, args)
	}
	if r.peer == nil {
		return nil, fmt.Errorf("no active client")
	}
	return r.d.call(r.peer, method, args)
}

func (r *Runtime) luaCreatorCall(L *lua.LState, server, creator, name string, params M) int {
	method := creator + "." + name
	// A creator-qualified method cannot turn into a control call such as
	// session.destroy or client.action, even when routed to another host.
	if !strings.Contains(creator, ".") || !blockOperation(method) {
		return push(L, nil, fmt.Errorf("netapi: no handler for method %q", method))
	}
	v, err := r.luaRPC(L, server, method, params)
	return push(L, v, err)
}

func (r *Runtime) luaBlockCall(L *lua.LState) int {
	return r.luaCreatorCall(L, L.OptString(4, ""), L.CheckString(1), L.CheckString(2), table(L, 3))
}

func (r *Runtime) resolveLuaBlock(L *lua.LState, server, query, sid, bid string) (string, string, error) {
	if query == "" || query == bid {
		return bid, sid, nil
	}

	// Labels and abbreviated IDs are scoped to the action. A complete ID
	// can name a different session, even when the current one is attached.
	params := M{"kinds": []any{"block"}, "queries": []any{query}}
	full, _ := parseBlockID(query)
	if full != "" {
		params["scope"] = M{"session": full}
	} else if sid != "" || bid != "" {
		ctx := M{}
		if sid != "" {
			ctx["session_id"] = sid
		}
		if bid != "" {
			ctx["block_id"] = bid
		}
		params["context"] = ctx
	}
	reply, err := r.luaRPC(L, server, "target.resolve", params)
	if err != nil {
		return "", "", err
	}
	result, _ := reply.(M)
	if raw, ok := reply.(json.RawMessage); ok {
		if err := json.Unmarshal(raw, &result); err != nil {
			return "", "", err
		}
	}
	rows := asMaps(result, "results")
	if len(rows) != 1 {
		return "", "", fmt.Errorf("target.resolve: expected one result for %q", query)
	}
	row := rows[0]
	switch str(row, "status") {
	case "resolved":
		t := obj(row, "target")
		if str(t, "block_id") == "" || str(t, "session_id") == "" {
			return "", "", fmt.Errorf("target.resolve: incomplete block target for %q", query)
		}
		return str(t, "block_id"), str(t, "session_id"), nil
	case "ambiguous":
		return "", "", fmt.Errorf("%q matches %d blocks, so name one by its ID", query, len(list(row, "candidates")))
	default:
		if full != "" {
			return "", "", fmt.Errorf("no open block has ID %q", query)
		}
		if reason := str(row, "reason"); reason != "" {
			return "", "", fmt.Errorf("%s", reason)
		}
		return "", "", fmt.Errorf("no block matches %q", query)
	}
}

func (r *Runtime) luaBlockHandle(L *lua.LState) int {
	const kind = "rex.block_handle"
	h := luaBlock{server: L.OptString(3, "")}
	if original := asLuaBlock(L.Get(1)); original != nil {
		h = *original
	} else {
		var query string
		switch v := L.Get(1).(type) {
		case lua.LString:
			query = string(v)
		case *lua.LNilType:
		default:
			L.Error(lua.LString(fmt.Sprintf("bad argument #1 to block (block ID, label or block handle expected, got %s)", v.Type())), 3)
		}
		var err error
		h.id, h.session, err = r.resolveLuaBlock(L, h.server, query, L.OptString(4, ""), L.OptString(5, ""))
		if err != nil {
			return push(L, nil, err)
		}
		if h.id == "" {
			L.Error(lua.LString(`rex.block: there is no current block, so pass a block ID or label, such as rex.block("tests")`), 3)
		}
	}
	if creator, ok := L.Get(2).(lua.LString); ok {
		h.creator = string(creator)
	}
	mt := L.GetTypeMetatable(kind)
	if mt == lua.LNil {
		mt = L.NewTypeMetatable(kind)
		L.SetField(mt, "__metatable", lua.LString(kind))
		L.SetField(mt, "__tostring", L.NewFunction(func(L *lua.LState) int {
			target := asLuaBlock(L.Get(1))
			if target == nil {
				L.ArgError(1, "block handle expected")
			}
			L.Push(lua.LString(target.id))
			return 1
		}))
		L.SetField(mt, "__eq", L.NewFunction(func(L *lua.LState) int {
			a, b := asLuaBlock(L.Get(1)), asLuaBlock(L.Get(2))
			L.Push(lua.LBool(a != nil && b != nil && a.id == b.id && a.server == b.server))
			return 1
		}))
		methods := L.NewTable()
		for _, name := range []string{"call", "close", "event"} {
			methods.RawSetString(name, L.NewFunction(r.luaBlockMethod(name)))
		}
		L.SetField(mt, "__index", L.NewFunction(func(L *lua.LState) int {
			target := asLuaBlock(L.Get(1))
			key, ok := L.Get(2).(lua.LString)
			if !ok || target == nil {
				return 0
			}
			switch key {
			case "id":
				L.Push(lua.LString(target.id))
			case "session_id":
				L.Push(lua.LString(target.session))
			case "call", "close", "event":
				L.Push(methods.RawGet(key))
			default:
				L.Push(L.NewFunction(r.luaBlockMethod(string(key))))
			}
			return 1
		}))
	}
	user := L.NewUserData()
	user.Value = &h
	L.SetMetatable(user, mt)
	L.Push(user)
	return 1
}

func (r *Runtime) luaBlockMethod(name string) lua.LGFunction {
	return func(L *lua.LState) int {
		h := asLuaBlock(L.Get(1))
		if h == nil {
			L.RaiseError("block handle methods are called with a colon, as in pane:%s{...}, not pane.%s{...}", name, name)
		}
		params := M{"session_id": h.session, "block_id": h.id}
		method := "block.method"
		switch name {
		case "close":
			method = "block.close"
			if opts := L.Get(2); opts != lua.LNil {
				if opts.Type() != lua.LTTable {
					L.ArgError(1, fmt.Sprintf("close takes a table of arguments, got %s", opts.Type()))
				}
				params = table(L, 2)
				params["session_id"], params["block_id"] = h.session, h.id
			}
		case "event":
			method = "block.event"
			L.CheckTable(2)
			event := table(L, 2)
			kind := str(event, "type")
			if kind == "" {
				L.ArgError(1, `event needs a type, such as { type = "paste", text = "hello" }`)
			}
			payload, nested := event["payload"]
			if !nested {
				delete(event, "type")
				payload = event
			}
			params["event"] = M{"type": kind, "payload": payload}
		default:
			fn, pos := name, 2
			if name == "call" {
				fn, pos = L.CheckString(2), 3
			}
			if L.Get(pos) != lua.LNil {
				params["args"] = fromLua(L.Get(pos), 0)
			}
			if h.creator != "" {
				return r.luaCreatorCall(L, h.server, h.creator, fn, params)
			}
			params["method"] = fn
		}
		v, err := r.luaRPC(L, h.server, method, params)
		if err == nil && name == "event" {
			v = true
		}
		return push(L, v, err)
	}
}
