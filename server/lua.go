package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"path/filepath"
	"sync"
	"time"

	lua "github.com/yuin/gopher-lua"
)

//go:embed rex.lua
var bootstrap string

type Runtime struct {
	eventSession string
	work         *processScope
	sync.Mutex
	L      *lua.LState
	d      *Server
	meta   M
	peer   *Peer
	events chan []byte
	stop   chan struct{}
}

func fromLua(v lua.LValue, depth int) any {
	if depth > 32 {
		panic("Lua table too deep or cyclic")
	}
	switch x := v.(type) {
	case lua.LString:
		return string(x)
	case lua.LNumber:
		n := float64(x)
		if math.IsNaN(n) || math.IsInf(n, 0) {
			panic("expected a finite number")
		}
		return n
	case lua.LBool:
		return bool(x)
	case *lua.LTable:
		if x.RawGetString("_handle") == lua.LTrue {
			return x.RawGetString("id").String()
		}
		obj := M{}
		array := true
		count := 0
		x.ForEach(func(k, v lua.LValue) {
			count++
			if k != lua.LNumber(count) {
				array = false
			}
			obj[k.String()] = fromLua(v, depth+1)
		})
		if array && count > 0 {
			a := make([]any, count)
			for i := range a {
				a[i] = obj[fmt.Sprint(i+1)]
			}
			return a
		}
		return obj
	case *lua.LNilType:
		return nil
	default:
		panic("cannot encode " + v.Type().String())
	}
}
func toLua(L *lua.LState, v any) lua.LValue {
	switch x := v.(type) {
	case string:
		return lua.LString(x)
	case bool:
		return lua.LBool(x)
	case int:
		return lua.LNumber(x)
	case float64:
		return lua.LNumber(x)
	case nil:
		return lua.LNil
	case M:
		t := L.NewTable()
		for k, val := range x {
			t.RawSetString(k, toLua(L, val))
		}
		return t
	case []any:
		t := L.NewTable()
		for _, val := range x {
			t.Append(toLua(L, val))
		}
		return t
	default:
		var data any
		json.Unmarshal(encoded(x), &data)
		return toLua(L, data)
	}
}
func table(L *lua.LState, n int) M {
	v, _ := fromLua(L.Get(n), 0).(M)
	if v == nil {
		return M{}
	}
	return v
}
func push(L *lua.LState, v any, e error) int {
	if e != nil {
		L.Push(lua.LNil)
		L.Push(lua.LString(e.Error()))
		return 2
	}
	L.Push(toLua(L, v))
	return 1
}
func (r *Runtime) invoke(name string, args ...any) (result any, err error) {
	L := r.L
	top := L.GetTop()
	defer func() {
		L.SetTop(top)
		if v := recover(); v != nil {
			err = fmt.Errorf("%v", v)
		}
	}()
	vals := []lua.LValue{}
	for _, arg := range args {
		vals = append(vals, toLua(L, arg))
	}
	if e := L.CallByParam(lua.P{Fn: L.GetGlobal(name), NRet: 1, Protect: true}, vals...); e != nil {
		return nil, e
	}
	return fromLua(L.Get(-1), 0), nil
}
func newRuntime(d *Server) *Runtime {
	L := lua.NewState()
	r := &Runtime{L: L, d: d, meta: M{}, events: make(chan []byte, 128), stop: make(chan struct{})}
	register := func(name string, f lua.LGFunction) { L.SetGlobal(name, L.NewFunction(f)) }
	register("_encode", func(L *lua.LState) int {
		v := fromLua(L.Get(1), 0)
		if flag(table(L, 2), "indent", false) {
			buf, e := json.MarshalIndent(v, "", "  ")
			return push(L, string(buf), e)
		}
		return push(L, string(encoded(v)), nil)
	})
	register("_decode", func(L *lua.LState) int {
		var v any
		e := json.Unmarshal([]byte(L.CheckString(1)), &v)
		return push(L, v, e)
	})
	register("_sleep", func(L *lua.LState) int { time.Sleep(time.Duration(float64(L.CheckNumber(1)) * 1e9)); return 0 })
	register("_rpc", func(L *lua.LState) int {
		method := L.CheckString(1)
		if method == "client.action" || method == "client.key" || method == "client.set_script" || method == "lua.run" || method == "server.config_reload" {
			return push(L, nil, fmt.Errorf("recursive %s", method))
		}
		if r.peer == nil {
			return push(L, nil, fmt.Errorf("no active client"))
		}
		result, e := d.call(r.peer, method, table(L, 2))
		return push(L, result, e)
	})
	register("_exec", func(L *lua.LState) int { return r.runProcess(L, false, false) })
	register("_start", func(L *lua.LState) int { return r.runProcess(L, true, false) })
	register("_session_exec", func(L *lua.LState) int { return r.runProcess(L, false, true) })
	register("_prompt", func(L *lua.LState) int {
		if r.peer == nil || !r.peer.gui {
			return push(L, nil, fmt.Errorf("no_client"))
		}
		key := id("prompt")
		ch := make(chan M, 1)
		opts := table(L, 2)
		d.Lock()
		d.prompts[key] = ch
		r.peer.send(encoded(M{"type": "prompt", "kind": L.CheckString(1), "options": opts, "request_id": key}))
		d.Unlock()
		defer func() { d.Lock(); delete(d.prompts, key); d.Unlock() }()
		select {
		case answer := <-ch:
			if reason := str(answer, "error"); reason != "" {
				return push(L, nil, fmt.Errorf("%s", reason))
			}
			if answer["value"] == nil {
				return push(L, nil, fmt.Errorf("cancelled"))
			}
			return push(L, answer["value"], nil)
		case <-time.After(time.Duration(clamp(num(opts, "timeout", 300), 1, 3600) * 1e9)):
			return push(L, nil, fmt.Errorf("timeout"))
		case <-r.peer.done:
			return push(L, nil, fmt.Errorf("no_client"))
		}
	})
	if e := L.DoString(bootstrap); e != nil {
		panic(e)
	}
	path := filepath.Dir(configPath())
	pkg := L.GetGlobal("package").(*lua.LTable)
	pkg.RawSetString("path", lua.LString(path+"/?.lua;"+path+"/?/init.lua;"+pkg.RawGetString("path").String()))
	return r
}
func (d *Server) reload() error {
	r := newRuntime(d)
	file := configPath()
	var err error
	if _, e := os.Stat(file); !os.IsNotExist(e) {
		err = r.L.DoFile(file)
		r.finishWork()
	}
	if err == nil {
		var v any
		v, err = r.invoke("_metadata")
		r.meta, _ = v.(M)
	}
	d.Lock()
	defer d.Unlock()
	if err != nil {
		r.L.Close()
		d.configError = err.Error()
		d.event("config_error", M{"error": err.Error()})
		return err
	}
	old := d.config
	d.config = r
	d.configError = ""
	close(old.stop)
	go r.loop()
	d.event("config_reloaded", M{"path": file})
	return nil
}
func (r *Runtime) publish(name string, data M) {
	if sid := str(data, "session_id"); sid != "" && r.eventSession != "" && r.eventSession != sid && name != "session_created" && name != "session_destroyed" {
		return
	}
	select {
	case r.events <- encoded(M{"name": name, "data": data}):
	default:
	}
}
func (r *Runtime) loop() {
	for {
		select {
		case <-r.stop:
			return
		case buf := <-r.events:
			var msg M
			json.Unmarshal(buf, &msg)
			name := str(msg, "name")
			ev := obj(msg, "data")
			r.Lock()
			ctx := M{"origin": "event", "session_id": ev["session_id"], "block_id": ev["block_id"], "client_id": ev["client_id"]}
			r.peer = &Peer{}
			r.invoke("_context", ctx)
			if _, e := r.invoke("_dispatch", name, ev); e != nil {
				log.Println(e)
			}
			r.finishWork()
			r.peer = nil
			r.Unlock()
		}
	}
}
func (d *Server) action(peer *Peer, method string, p M) (any, error) {
	d.Lock()
	r := d.config
	if peer.script != nil && obj(peer.script.meta, "actions")[str(p, "action")] != nil {
		r = peer.script
	}
	client := d.client(peer, str(p, "client_id"))
	ctx := M{"origin": first(str(p, "origin"), "action"), "server": d.HostID}
	if client != nil {
		ctx["client_id"] = client.ID
	}
	if s := d.session(first(str(p, "session_id"), str(p, "block_id"), d.Active)); s != nil {
		ctx["session_id"] = s.ID
		if w := s.window(first(str(p, "block_id"), s.Active)); w != nil {
			ctx["block_id"] = first(str(p, "block_id"), w.Focus)
		}
	}
	d.Unlock()
	if method == "lua.run" {
		r = newRuntime(d)
		defer r.L.Close()
	}
	r.Lock()
	defer r.Unlock()
	defer r.finishWork()
	r.peer = client
	if r.peer == nil {
		r.peer = peer
	}
	defer func() { r.peer = nil }()
	args := obj(p, "args")
	r.invoke("_context", ctx, args)
	var result any
	var err error
	if method == "lua.run" {
		return r.script(peer, p, ctx)
	}
	result, err = r.invoke("_perform", str(p, "action"), args)
	if err != nil {
		return nil, err
	}
	m, _ := result.(M)
	if client != nil {
		for _, v := range list(m, "queue") {
			a, _ := v.(M)
			a["type"] = "perform"
			client.send(encoded(a))
		}
	}
	return M{"result": m["result"], "client_actions": m["queue"]}, nil
}
