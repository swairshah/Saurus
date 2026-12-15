package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

//go:embed scripts.lua
var scriptLibrary string

func (r *Runtime) script(peer *Peer, p M, ctx M) (any, error) {
	d, L := r.d, r.L
	started := time.Now()
	stopped := false
	code := 0
	set := func(name string, f lua.LGFunction) { L.SetGlobal(name, L.NewFunction(f)) }
	set("_now", func(L *lua.LState) int { return push(L, time.Since(started).Seconds(), nil) })
	set("_stopped", func(L *lua.LState) int { return push(L, stopped, nil) })
	set("_end_script", func(L *lua.LState) int {
		code = L.OptInt(1, 0)
		stopped = true
		L.RaiseError("script stopped")
		return 0
	})
	set("_next_event", func(L *lua.LState) int {
		timer := time.NewTimer(time.Duration(float64(L.CheckNumber(1)) * 1e9))
		defer timer.Stop()
		select {
		case <-peer.done:
			L.RaiseError("client disconnected")
		case <-d.stop:
			L.RaiseError("server stopped")
		case <-timer.C:
			return 0
		case out := <-r.scope().chunks:
			r.callback(out)
			return 0
		case msg := <-r.events:
			return push(L, json.RawMessage(msg), nil)
		}
		return 0
	})
	set("_invoke_config", func(L *lua.LState) int {
		result, e := d.action(peer, "client.action", M{"action": L.CheckString(1), "args": table(L, 2), "session_id": ctx["session_id"], "block_id": ctx["block_id"], "client_id": ctx["client_id"]})
		return push(L, result, e)
	})
	set("print", func(L *lua.LState) int {
		fields := []string{}
		for i := 1; i <= L.GetTop(); i++ {
			fields = append(fields, L.ToStringMeta(L.Get(i)).String())
		}
		peer.send(encoded(M{"type": "log", "message": strings.Join(fields, "\t")}))
		return 0
	})
	if e := L.DoString(scriptLibrary); e != nil {
		return nil, e
	}
	if e := L.DoString("function __script()\n" + str(p, "script") + "\nend"); e != nil {
		return nil, e
	}
	if !flag(p, "all", false) {
		r.eventSession = str(ctx, "session_id")
	}
	d.Lock()
	if d.scripts == nil {
		d.scripts = map[*Runtime]bool{}
	}
	d.scripts[r] = true
	d.Unlock()
	defer func() { d.Lock(); delete(d.scripts, r); d.Unlock() }()
	result, err := r.invoke("__script")
	if err == nil && !stopped {
		_, err = r.invoke("_drain")
	}
	if stopped {
		if code < 0 || code > 255 {
			return nil, fmt.Errorf("exit status out of range")
		}
		return M{"exit_code": code}, nil
	}
	return M{"result": result}, err
}

func (d *Server) setScript(peer *Peer, p M) (M, error) {
	scripts := list(p, "scripts")
	r := newRuntime(d)
	defer r.finishWork()
	for i, val := range scripts {
		src, _ := val.(M)
		chunk, e := r.L.Load(strings.NewReader(str(src, "source")), first(str(src, "name"), fmt.Sprintf("script-%d", i+1)))
		if e == nil {
			e = r.L.CallByParam(lua.P{Fn: chunk, Protect: true, NRet: 0})
		}
		if e != nil {
			r.L.Close()
			return nil, e
		}
	}
	meta, e := r.invoke("_metadata")
	if e != nil {
		r.L.Close()
		return nil, e
	}
	r.meta, _ = meta.(M)
	keys := []string{}
	for k, v := range obj(r.meta, "bindings") {
		binding, _ := v.(M)
		if strings.HasPrefix(str(binding, "action"), "__key_") && !strings.Contains(k, ">") {
			keys = append(keys, k)
		}
	}
	d.Lock()
	peer.script = r
	d.Unlock()
	return M{"all_keys": false, "bindings": keys, "diagnostics": []M{}}, nil
}
func (d *Server) boundKey(peer *Peer, p M) (any, bool, error) {
	ev := obj(p, "key")
	if str(ev, "action") == "release" {
		return nil, false, nil
	}
	key := strings.TrimPrefix(strings.TrimPrefix(str(ev, "key"), "key_"), "arrow_")
	mods := strings.Split(str(ev, "mods"), "+")
	chord := ""
	for _, mod := range []string{"ctrl", "alt", "shift", "super"} {
		for _, m := range mods {
			if m == mod {
				if m == "super" {
					m = "cmd"
				}
				chord += m + "+"
			}
		}
	}
	chord += key
	path := ""
	for _, prefix := range list(p, "prefix") {
		path += fmt.Sprint(prefix) + ">"
	}
	path += chord
	d.Lock()
	r := peer.script
	if r == nil || obj(r.meta, "bindings")[path] == nil {
		r = d.config
	}
	binding := obj(obj(r.meta, "bindings"), path)
	d.Unlock()
	act := str(binding, "action")
	if act == "" {
		return nil, false, nil
	}
	ctx := M{"session_id": p["session_id"], "block_id": p["block_id"], "client_id": peer.ID, "origin": "key"}
	if !strings.HasPrefix(act, "__key_") && obj(r.meta, "actions")[act] == nil {
		peer.send(encoded(M{"type": "perform", "action": act, "args": binding["args"]}))
		return M{"handled": true}, true, nil
	}
	args := obj(binding, "args")
	if strings.HasPrefix(act, "__key_") {
		args = M{"keybinding": chord, "prefix": p["prefix"], "key": ev}
	}
	r.Lock()
	defer r.Unlock()
	defer r.finishWork()
	r.peer = peer
	defer func() { r.peer = nil }()
	r.invoke("_context", ctx, args)
	result, err := r.invoke("_perform", act, args)
	if err != nil {
		return nil, true, err
	}
	x, _ := result.(M)
	for _, item := range list(x, "queue") {
		a, _ := item.(M)
		a["type"] = "perform"
		peer.send(encoded(a))
	}
	if strings.HasPrefix(act, "__key_") && !flag(x, "result", false) {
		return nil, false, nil
	}
	return M{"handled": true}, true, nil
}
