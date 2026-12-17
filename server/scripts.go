package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"maps"
	"slices"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

//go:embed scripts.lua
var scriptLibrary string

func (r *Runtime) script(peer *Peer, p M, ctx M, cmd *doInvocation) (any, error) {
	d, L := r.d, r.L
	r.scriptMode = true
	r.scriptCaller = peer
	setLog := func(L *lua.LState) int {
		if L.CheckString(1) != "debug" || flag(p, "verbose", false) {
			r.scriptLog(L.CheckString(1) + ": " + L.CheckString(2))
		}
		return 0
	}
	r.register("_script_log", setLog)
	started := time.Now()
	code := 0
	set := r.register
	origin := first(str(p, "origin"), "cli")
	if r.public != nil {
		set("_deliver_action", func(L *lua.LState) int {
			target, err := r.public.queueTarget(str(ctx, "client_id"))
			if err == nil {
				err = r.public.performQueued(target, origin, table(L, 1))
			}
			return push(L, true, err)
		})
	}
	if cmd != nil {
		r.scope().cliReady = make(chan struct{}, 1)
		set("_script_notice", func(L *lua.LState) int {
			r.scriptLog(L.CheckString(1))
			return 0
		})
	}
	set("_timer_token", func(L *lua.LState) int {
		token := L.NewUserData()
		L.SetMetatable(token, L.CheckTable(1))
		L.Push(token)
		return 1
	})
	set("_now", func(L *lua.LState) int { return push(L, time.Since(started).Seconds(), nil) })
	// Looking up a pane and running timers need no server-wide subscription.
	// Waits and listeners also receive global events, even when publishPublic
	// filters session events to the selected session.
	subscribed := false
	set("_listen", func(L *lua.LState) int {
		if r.public != nil && !subscribed {
			if _, err := r.public.call("session.attach_all", M{"event_scope": "all"}); err != nil {
				L.RaiseError("%v", err)
			}
			subscribed = true
		}
		return 0
	})
	set("_stopped", func(L *lua.LState) int { return push(L, r.scriptExit, nil) })
	set("_end_script", func(L *lua.LState) int {
		code = L.OptInt(1, 0)
		r.scriptExit = true
		L.RaiseError("script stopped")
		return 0
	})
	set("_next_event", func(L *lua.LState) int {
		timer := time.NewTimer(time.Duration(float64(L.CheckNumber(1)) * 1e9))
		defer timer.Stop()
		mode := L.OptString(2, "")
		var events <-chan struct{}
		if mode != "sleep" {
			events = r.events.ready(mode == "wait")
		}
		scope := r.scope()
		var output <-chan struct{}
		if L.CheckBool(3) {
			output = scope.cliReady
		}
		select {
		case <-peer.done:
			L.RaiseError("client disconnected")
		case <-d.stop:
			L.RaiseError("server stopped")
		case <-timer.C:
			return 0
		case <-output:
			if out, ok := scope.nextCLIOutput(); ok {
				r.callback(out)
			}
			return 0
		case out := <-scope.chunks:
			r.callback(out)
			return 0
		case <-events:
			msg, lost := r.events.take(mode == "wait")
			if lost > 0 {
				r.scriptLog(fmt.Sprintf("Warning: Lua event queue full: dropped %d events", lost))
			}
			if msg != nil {
				return push(L, json.RawMessage(msg), nil)
			}
		}
		return 0
	})
	set("_invoke_config", func(L *lua.LState) int {
		if r.public != nil {
			name := L.CheckString(1)
			result, e := r.public.namedAction(M{"action": name, "args": table(L, 2), "session_id": ctx["session_id"], "block_id": ctx["block_id"]})
			if failure, ok := e.(*requestError); ok {
				e = fmt.Errorf("%s", strings.TrimPrefix(failure.message, "client.action: "))
			}
			if e == nil {
				e = r.public.deliverQueue(name, str(ctx, "client_id"), origin, result, false)
			}
			return push(L, result, e)
		}
		if sid := str(ctx, "session_id"); sid != "" {
			d.Lock()
			if peer.revision > 0 && !peer.gui && peer.scope == "" && d.session(sid) != nil {
				d.attachClient(peer, sid)
			}
			d.Unlock()
		}
		result, e := d.action(peer, "client.action", M{"action": L.CheckString(1), "args": table(L, 2), "session_id": ctx["session_id"], "block_id": ctx["block_id"]})
		return push(L, result, e)
	})
	set("print", func(L *lua.LState) int {
		fields := []string{}
		for i := 1; i <= L.GetTop(); i++ {
			fields = append(fields, L.ToStringMeta(L.Get(i)).String())
		}
		if r.public != nil {
			fmt.Println(strings.Join(fields, "\t"))
		} else {
			peer.send(encoded(M{"type": "log", "message": strings.Join(fields, "\t")}))
		}
		return 0
	})
	L.SetGlobal("print", r.api.RawGetString("print"))
	if e := r.loadLibrary(scriptLibrary, "scripts.lua"); e != nil {
		return nil, e
	}
	chunk, loadError := L.Load(strings.NewReader(str(p, "script")), first(str(p, "script_name"), "-e"))
	if loadError != nil {
		return nil, loadError
	}
	r.api.RawSetString("__script", chunk)
	if r.public == nil && !flag(p, "all", false) {
		r.eventSession = str(ctx, "session_id")
	}
	d.Lock()
	if d.scripts == nil {
		d.scripts = map[*Runtime]bool{}
	}
	d.scripts[r] = true
	d.Unlock()
	defer func() { d.Lock(); delete(d.scripts, r); d.Unlock() }()
	r.loading = true
	result, err := r.invoke("__script")
	r.loading = false
	if cmd != nil {
		if err == nil && !r.scriptExit && cmd.action != "" {
			result, err = cmd.scriptAction(r)
		}
		if r.scriptExit && code == 0 {
			result, err = nil, nil
		}
		if err == nil && (!r.scriptExit || code == 0) {
			if err = cmd.printResult(result); err != nil {
				return nil, err
			}
		}
	}
	if err == nil && !r.scriptExit && (cmd == nil || cmd.action == "") {
		if cmd == nil {
			_, err = r.invoke("_drain")
		} else {
			scope := "every session"
			if sid := str(ctx, "session_id"); sid != "" {
				scope = "session " + first(str(r.public.views[sid], "label"), sid)
			}
			_, err = r.invoke("_drain", cmd.duration.Seconds(), cmd.failFast, scope)
		}
	}
	if r.scriptExit {
		if code < 0 || code > 255 {
			return nil, fmt.Errorf("exit status out of range")
		}
		return M{"exit_code": code}, nil
	}
	return M{"result": result}, err
}

func (d *Server) setScript(peer *Peer, p M) (M, error) {
	scripts := list(p, "scripts")
	r := newClientRuntime(d)
	installed := false
	defer func() {
		if !installed {
			r.cancel()
			r.L.Close()
		}
	}()
	r.loading = true
	for i, val := range scripts {
		src, _ := val.(M)
		name := first(str(src, "name"), fmt.Sprintf("script-%d", i+1))
		chunk, e := r.L.Load(strings.NewReader(str(src, "source")), name)
		if e == nil {
			e = r.L.CallByParam(lua.P{Fn: chunk, Protect: true, NRet: 0})
		}
		if e != nil {
			return nil, badRequest(fmt.Sprintf("client script request: %s: %v", name, e))
		}
	}
	r.loading = false
	meta, e := r.invoke("_metadata")
	if e != nil {
		return nil, e
	}
	r.meta, _ = meta.(M)
	if err := r.readKeys(); err != nil {
		return nil, err
	}
	keys := []string{}
	for k := range r.keyPaths {
		if seq, err := parseSequence(k); err == nil && len(seq) == 1 {
			keys = append(keys, k)
		}
	}
	slices.Sort(keys)
	d.Lock()
	if peer.script != nil {
		peer.script.cancel()
	}
	peer.script = r
	installed = true
	d.Unlock()
	result := M{}
	if len(keys) > 0 {
		result["bindings"] = keys
	}
	if len(r.diagnostics) > 0 {
		result["diagnostics"] = r.diagnostics
	}
	return result, nil
}

func (d *Server) boundKey(peer *Peer, p M) (any, bool, error) {
	raw, _ := p["key"].(M)
	input, err := decodeKeyEvent(raw)
	if err != nil {
		return nil, true, err
	}
	if input == nil {
		return M{"handled": false}, true, nil
	}
	p["key"] = input
	d.Lock()
	block, e := d.actionScope(peer, p, true)
	script, config, gui := peer.script, d.config, peer.gui
	d.Unlock()
	if e != nil {
		return nil, true, e
	}
	unhandled := M{"handled": false}
	if str(input, "action") == "release" {
		if block != nil {
			return nil, false, nil
		}
		return unhandled, true, nil
	}
	event, e := keyEvent(input, p, list(p, "prefix"))
	if e != nil {
		return nil, true, e
	}
	path := ""
	for _, k := range list(event, "prefix") {
		path += k.(string) + ">"
	}
	ctx := M{"session_id": p["session_id"], "block_id": p["block_id"], "client_id": peer.ID, "origin": "key"}
	// A local desktop key can use rex.servers() just like a named action.
	// Keep the session and fallback input on this server.
	var routes actionRoutes
	if gui && p["servers"] != nil {
		routes, e = routesFor(M{"servers": p["servers"]})
		if e != nil {
			return nil, true, e
		}
	}
	for _, r := range []*Runtime{script, config} {
		if r == nil {
			continue
		}
		match := path + str(event, "keybinding")
		if !r.keyPaths[match] {
			match = path + str(event, "physical_keybinding")
		}
		if !r.keyPaths[match] {
			continue
		}
		handled, e := r.keyFunction(peer, ctx, match, event, routes)
		if e != nil {
			return nil, true, e
		}
		if handled {
			return M{"handled": true}, true, nil
		}
	}
	if block == nil {
		return unhandled, true, nil
	}
	return nil, false, nil
}

// Both public client.key and the desktop's routed callbacks present the same
// event to Lua. Only the public endpoint writes unhandled input to the PTY.
func keyEvent(input, scope M, rawPrefix []any) (M, error) {
	name := str(input, "key")
	if input["key"] == nil {
		return nil, badRequest("key is required")
	}
	prefix := make([]any, 0, len(rawPrefix))
	for i, raw := range rawPrefix {
		part, _ := raw.(string)
		k, err := parseChord(part)
		if err != nil {
			return nil, badRequest(fmt.Sprintf("prefix[%d] %q: %s", i, part, err))
		}
		prefix = append(prefix, k)
	}
	var mods, physical string
	for _, mod := range strings.Split(str(input, "mods"), "+") {
		switch mod {
		case "shift", "ctrl", "alt", "super", "cmd":
			mods += mod + "+"
		}
	}
	for _, part := range strings.Split(name, "_") {
		if len(part) > 0 {
			physical += strings.ToUpper(part[:1]) + part[1:]
		}
	}
	payload := M{"action": "press", "key": name, "mods": "", "consumed_mods": "", "text": "", "unshifted_codepoint": 0, "composing": false}
	for k := range payload {
		if v, ok := input[k]; ok {
			payload[k] = v
		}
	}
	event := maps.Clone(payload)
	event["payload"] = payload
	event["type"] = "key"
	event["source"] = "input"
	event["keybinding"] = canonicalKey(mods + logicalKey(input))
	event["physical_keybinding"] = canonicalKey(mods + "[" + physical + "]")
	event["session_id"] = scope["session_id"]
	event["block_id"] = scope["block_id"]
	if len(prefix) != 0 {
		event["prefix"] = prefix
	}
	return event, nil
}

func (r *Runtime) keyFunction(peer *Peer, ctx M, path string, event M, routes actionRoutes) (bool, error) {
	r.Lock()
	defer r.Unlock()
	defer r.finishWork()
	r.peer = peer
	defer func() { r.peer = nil }()
	defer r.beginAction("__key_"+path, peer)()
	r.frame.routes = routes
	// A key handler gets its scope through the first callback argument.
	r.invoke("_context", ctx, nil, true)
	result, err := r.invoke("_dispatch_key", path, event)
	if r.root.Context().Err() != nil {
		return false, &requestError{"conflict", "configuration reloaded during key handler", 409}
	}
	if r.L.Context().Err() != nil {
		return false, &requestError{"timeout", "key handler exceeded 5 seconds", 504}
	}
	if err != nil {
		return false, &requestError{"internal", err.Error(), 500}
	}
	v, _ := result.(M)
	if len(list(v, "queue")) != 0 {
		return false, &requestError{"internal", "a key handler cannot queue client actions", 500}
	}
	return flag(v, "handled", false), nil
}
