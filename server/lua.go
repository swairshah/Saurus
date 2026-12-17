package main

import (
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"path/filepath"
	"strings"
	"sync"

	lua "github.com/yuin/gopher-lua"
)

//go:embed rex.lua
var bootstrap string

type Runtime struct {
	moduleRoot   string
	watchPorts   bool
	resume       resumeBook
	loading      bool
	plugins      map[string]pluginSpec
	root         *lua.LState
	api          *lua.LTable
	frame        *actionFrame
	scriptMode   bool
	scriptExit   bool
	scriptCaller *Peer
	diagnostics  []M
	hostWarnings []M
	public       *publicClient
	eventSession string
	work         *processScope
	sync.Mutex
	L             *lua.LState
	d             *Server
	meta          M
	keys          M
	keyPaths      map[string]bool
	argChecks     map[string]*actionValidator
	configVersion M
	peer          *Peer
	subscriptions M
	events        luaEvents
	stop          <-chan struct{}
	cancel        context.CancelFunc
}

func fromLua(v lua.LValue, depth int) any {
	return luaValue(v, depth, make(map[*lua.LTable]bool))
}
func luaValue(v lua.LValue, depth int, ancestors map[*lua.LTable]bool) any {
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
	case *lua.LUserData:
		if h := asLuaBlock(x); h != nil {
			return h.id
		}
		panic("cannot encode Lua userdata as JSON")
	case *lua.LTable:
		if ancestors[x] {
			panic("cannot encode a table that contains itself")
		}
		ancestors[x] = true
		defer delete(ancestors, x)
		obj := M{}
		array := true
		count := 0
		x.ForEach(func(k, v lua.LValue) {
			count++
			if k != lua.LNumber(count) {
				array = false
			}
			obj[k.String()] = luaValue(v, depth+1, ancestors)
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
		panic("cannot encode Lua " + v.Type().String() + " as JSON")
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
	if e := L.CallByParam(lua.P{Fn: r.api.RawGetString(name), NRet: 1, Protect: true}, vals...); e != nil {
		return nil, e
	}
	return fromLua(L.Get(-1), 0), nil
}

// Keep the two embedded libraries in their own namespace. User modules
// can define globals like _keys and _context without replacing dispatch.
func (r *Runtime) loadLibrary(code, name string) error {
	chunk, err := r.L.Load(strings.NewReader(code), name)
	if err != nil {
		return err
	}
	r.L.SetFEnv(chunk, r.api)
	return r.L.CallByParam(lua.P{Fn: chunk, Protect: true})
}

func (r *Runtime) register(name string, f lua.LGFunction) {
	r.api.RawSetString(name, r.L.NewFunction(f))
}

func newRuntime(d *Server) *Runtime { return newRuntimeAt(d, "") }
func newRuntimeAt(d *Server, file string) *Runtime {
	L := lua.NewState()
	r := bootstrapRuntime(d, L, fileRuntime)
	// Only a file opened by this process supplies a module root. In
	// particular, script names in RPC payloads are display names, not paths.
	pkg := L.GetGlobal("package").(*lua.LTable)
	path := ""
	if file != "" {
		r.moduleRoot = filepath.Dir(file)
		path = filepath.Join(r.moduleRoot, "?.lua") + ";" + filepath.Join(r.moduleRoot, "?", "init.lua")
	}
	pkg.RawSetString("path", lua.LString(path))
	// Leave Lua's preload, file loader and module cache intact. The last
	// loader contributes a hint to require's diagnostic on a miss.
	pkg.RawGetString("loaders").(*lua.LTable).Append(L.NewFunction(func(L *lua.LState) int {
		if pkg.RawGetString("path") == lua.LString("") {
			L.Push(lua.LString("package.path is empty. Run a Lua file or set package.path explicitly to load modules from disk."))
		} else {
			L.Push(lua.LString("Only package.path is searched. Add other module directories there explicitly."))
		}
		return 1
	}))
	return r
}

// Per-client key scripts arrive over the wire. They use a smaller set of
// libraries than the server configuration and the CLI's Lua interpreter.
func newClientRuntime(d *Server) *Runtime {
	L := lua.NewState(lua.Options{SkipOpenLibs: true})
	lua.OpenBase(L)
	L.Pop(1)
	globals := L.Get(lua.GlobalsIndex).(*lua.LTable)
	globals.ForEach(func(k, _ lua.LValue) {
		switch k.String() {
		case "_G", "_VERSION", "_GOPHER_LUA_VERSION", "assert", "error", "getfenv", "getmetatable",
			"ipairs", "next", "pairs", "pcall", "rawequal", "rawget", "rawset", "select",
			"setfenv", "setmetatable", "tonumber", "tostring", "type", "unpack", "xpcall":
		default:
			globals.RawSet(k, lua.LNil)
		}
	})
	for _, open := range []lua.LGFunction{lua.OpenString, lua.OpenTable, lua.OpenMath} {
		L.Pop(open(L))
	}
	return bootstrapRuntime(d, L, clientRuntime)
}

// Attribute declarations to the script calling rex.bind, rex.action, etc.
// This also works in key scripts, which have no debug library.
func (r *Runtime) luaSource(L *lua.LState) int {
	at, ok := L.GetStack(2)
	if !ok {
		return push(L, "init.lua", nil)
	}
	if _, err := L.GetInfo("Sl", at, lua.LNil); err != nil {
		return push(L, "init.lua", nil)
	}
	file := strings.TrimPrefix(at.Source, "@")
	if !L.OptBool(1, false) {
		// rexd identifies the responsible plugin by its relative module
		// path. Don't expose parent directories or resolve linked plugins
		// to their source checkout in diagnostics sent to clients.
		if rel, err := filepath.Rel(r.moduleRoot, file); r.moduleRoot != "" && err == nil && filepath.IsLocal(rel) {
			file = filepath.ToSlash(rel)
		} else {
			file = filepath.Base(file)
		}
	}
	return push(L, fmt.Sprintf("%s:%d", file, at.CurrentLine), nil)
}

type runtimeKind int

const (
	fileRuntime runtimeKind = iota
	clientRuntime
)

func bootstrapRuntime(d *Server, L *lua.LState, kind runtimeKind) *Runtime {
	// All action threads inherit this configuration's lifetime. Canceling
	// it interrupts Lua instructions as well as parked prompts and jobs.
	ctx, cancel := context.WithCancel(context.Background())
	L.SetContext(ctx)
	r := &Runtime{L: L, root: L, diagnostics: []M{}, d: d, meta: M{}, stop: ctx.Done(), cancel: cancel}
	r.api = L.NewTable()
	L.Get(lua.GlobalsIndex).(*lua.LTable).ForEach(r.api.RawSet)
	register := r.register
	register("_source", r.luaSource)
	register("_encode", encodeLua)
	register("_queue_item", luaQueueItem)
	register("_block_handle", r.luaBlockHandle)
	register("_block_call", r.luaBlockCall)
	register("_setting", r.setResume)
	register("_declare_host", r.declareHost)
	register("_log", logLua)
	register("_diagnostic", r.diagnostic)
	register("_normalize_keys", normalizeKeys)
	register("_loading", func(L *lua.LState) int { return push(L, r.loading, nil) })
	register("_key_handler", func(L *lua.LState) int {
		return push(L, r.frame != nil && strings.HasPrefix(r.frame.name, "__key_"), nil)
	})
	register("_decode", func(L *lua.LState) int {
		var v any
		e := json.Unmarshal([]byte(L.CheckString(1)), &v)
		return push(L, v, e)
	})
	register("_servers", func(L *lua.LState) int {
		if r.frame == nil {
			return push(L, []string{}, nil)
		}
		return push(L, r.frame.routes.labels, nil)
	})
	register("_rpc", func(L *lua.LState) int {
		method := L.CheckString(1)
		params := table(L, 2)
		if err := validateLayoutInput(method, params); err != nil {
			return push(L, nil, err)
		}
		v, err := r.luaRPC(L, L.OptString(3, ""), method, params)
		// Only the session/client helpers diagnose typos. Raw rex.call
		// and errors forwarded through another client are ordinary failures.
		if failure, ok := asRequestError(err); ok && failure.code == "method_not_found" && L.OptBool(4, false) {
			if message := luaMethodError(method, r.scriptMode); message != "" {
				L.Error(lua.LString(message), 2)
			}
		}
		return push(L, v, err)
	})
	if kind == fileRuntime {
		register("_exec", func(L *lua.LState) int { return r.runProcess(L, false, false) })
		register("_start", func(L *lua.LState) int { return r.runProcess(L, true, false) })
		register("_session_exec", func(L *lua.LState) int { return r.runProcess(L, false, true) })
		register("_prompt", r.promptLua)
	}
	if e := r.loadLibrary(bootstrap, "rex.lua"); e != nil {
		panic(e)
	}
	api := r.api.RawGetString("rex").(*lua.LTable)
	api.RawSetString("invoke", L.NewFunction(r.invokeAction))
	layout := api.RawGetString("layout").(*lua.LTable)
	layout.RawSetString("block", L.NewFunction(luaLayoutBlock))
	for _, direction := range []string{"horizontal", "vertical"} {
		layout.RawSetString(direction, L.NewFunction(luaLayoutSplit(direction)))
	}
	if kind == clientRuntime {
		for _, name := range []string{"args", "exec", "ui", "plugin"} {
			api.RawSetString(name, lua.LNil)
		}
	}
	L.SetGlobal("rex", api)
	L.SetGlobal("saurus", api)
	return r
}

func (d *Server) reload() error {
	file, err := filepath.Abs(configPath())
	if err != nil {
		return err
	}
	r := newRuntimeAt(d, file)
	if _, e := os.Stat(file); !os.IsNotExist(e) {
		err = r.loadFile(file)
		r.finishWork()
	}
	if err == nil {
		var v any
		v, err = r.invoke("_metadata")
		r.meta, _ = v.(M)
		r.watchPorts = flag(r.meta, "port_events", false)
		delete(r.meta, "port_events")
		if err == nil {
			r.finishSettings()
			err = r.readKeys()
			if err == nil {
				err = r.readPlugins(file)
			}
		}
		if err == nil {
			v, err = r.invoke("_subscriptions")
			r.subscriptions, _ = v.(M)
		}
	}
	d.Lock()
	defer func() {
		syncNow := err == nil && d.plugins != nil
		d.Unlock()
		if syncNow {
			_ = d.syncPlugins("", false)
		}
	}()
	if err != nil {
		r.L.Close()
		d.configError = err.Error()
		d.scanPrograms(true)
		d.event("config_error", M{"error": err.Error()})
		return err
	}
	old := d.config
	r.versionKeys(d, old)
	previousHosts := d.book.hash
	d.config = r
	d.rebuildHosts()
	if previousHosts != "" && d.book.hash != previousHosts {
		d.event("hosts_changed", M{"hash": d.book.hash})
	}
	d.configError = ""
	for _, diagnostic := range r.diagnostics {
		if str(diagnostic, "severity") == "error" {
			d.configError = str(diagnostic, "source") + ": " + str(diagnostic, "message")
			break
		}
	}
	d.scanPrograms(true)
	old.cancel()
	if len(r.subscriptions) != 0 {
		go r.loop()
	}
	d.event("config_reloaded", M{"path": file, "generation": r.configVersion["generation"]})
	d.event("keymap_changed", r.configVersion)
	return nil
}

// Config handlers can only be registered during load. Check their names
// without entering the VM or allocating a queue entry while the server is
// locked. Match the aliases in _emit, including plugin-defined block events.
func (r *Runtime) subscribed(name string, data M) bool {
	if r == nil || len(r.subscriptions) == 0 {
		return false
	}
	if r.subscriptions[name] != nil {
		return true
	}
	if name == "block_event" {
		return r.subscriptions[str(data, "creator_name")+"."+str(data, "name")] != nil
	}
	prefix, kind, ok := strings.Cut(name, ".")
	if !ok {
		return false
	}
	creator := first(str(data, "creator_name"), "com.superlogical."+prefix)
	return r.subscriptions["block_event"] != nil || r.subscriptions[creator+"."+kind] != nil
}

func (r *Runtime) publish(name string, data M) {
	if sid := str(data, "session_id"); sid != "" && r.eventSession != "" && r.eventSession != sid && name != "session_created" && name != "session_destroyed" {
		return
	}
	r.events.publish(encoded(M{"name": name, "data": data}))
}
func (r *Runtime) loop() {
	// One reusable stack keeps configuration events serial while a job in
	// the current handler yields the VM to a shortcut or named action.
	r.Lock()
	listener, cancel := r.root.NewThread()
	r.Unlock()
	defer cancel()
	for {
		select {
		case <-r.stop:
			return
		case <-r.events.ready(false):
			buf, lost := r.events.take(false)
			if lost > 0 {
				log.Printf("Lua event queue full: dropped %d events", lost)
			}
			if buf == nil {
				continue
			}
			var msg M
			json.Unmarshal(buf, &msg)
			name := str(msg, "name")
			ev := obj(msg, "data")
			r.Lock()
			if r.root.Context().Err() != nil {
				r.Unlock()
				return
			}
			ctx := M{"origin": "event", "session_id": ev["session_id"], "block_id": ev["block_id"], "client_id": ev["client_id"]}
			r.L, r.root.G.CurrentThread = listener, listener
			r.peer = &Peer{}
			r.invoke("_context", ctx)
			if _, e := r.invoke("_dispatch", name, ev); e != nil && r.root.Context().Err() == nil {
				log.Println(e)
			}
			r.finishWork()
			r.peer = nil
			r.L, r.root.G.CurrentThread = r.root, r.root
			r.Unlock()
		}
	}
}
func (d *Server) action(peer *Peer, method string, p M) (any, error) {
	return d.actionWithYield(peer, method, p, nil)
}
func (d *Server) actionWithYield(peer *Peer, method string, p M, release func()) (any, error) {
	// client.action always runs as the caller. A CLI targets a desktop
	// separately with client.perform after it receives the action queue.
	if _, specified := p["client_id"]; method == "client.action" && specified {
		return nil, badRequest(fmt.Sprintf("client action request: decoding client.action input: \"client_id\" is not accepted: the request always acts as the calling client, %s, and cannot act as %s", peer.ID, str(p, "client_id")))
	}
	routes, routeError := routesFor(p)
	if routeError != nil {
		return nil, routeError
	}
	if str(p, "origin") == "script" {
		return nil, badRequest("origin script is reserved for rex.invoke")
	}
	d.Lock()
	r := d.config
	if peer.script != nil && obj(peer.script.meta, "actions")[str(p, "action")] != nil {
		r = peer.script
	}
	if method == "client.action" {
		if v, done, e := d.validateAction(peer, r, p); done {
			d.Unlock()
			return v, e
		}
	}
	legacyDesktop := peer.gui && !peer.actionReplies
	origin := str(p, "origin")

	if origin != "key" && origin != "palette" {
		origin = "api"
	}
	if method == "lua.run" {
		origin = "script"
	}
	ctx := M{"origin": origin, "client_id": peer.ID}
	var client *Peer
	if method == "lua.run" {
		client = d.client(peer, str(p, "client_id"))
		if client != nil && client != peer && client.disableControl {
			client = nil
		}
		if client != nil {
			ctx["client_id"] = client.ID
		}
	}
	if str(p, "server") != "" {
		ctx["server"] = p["server"]
		ctx["session_id"] = p["session_id"]
		ctx["block_id"] = p["block_id"]
	} else if s := d.session(first(str(p, "session_id"), str(p, "block_id"), d.Active)); s != nil && (method == "lua.run" || str(p, "session_id") != "" || str(p, "block_id") != "" || peer.gui) {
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
	r.peer = peer
	if method == "lua.run" && client != nil {
		r.peer = client
	}
	defer func() { r.peer = nil }()
	args := obj(p, "args")
	if strings.HasPrefix(str(p, "action"), "__key_") && args["payload"] != nil {
		event, e := keyEvent(obj(args, "payload"), ctx, list(args, "prefix"))
		if e != nil {
			return nil, e
		}
		args = event
	}
	if method != "lua.run" {
		defer r.beginAction(str(p, "action"), peer)()
		r.frame.release = release
		r.frame.routes = routes
	}
	r.invoke("_context", ctx, args, method == "client.action")
	var result any
	var err error
	if method == "lua.run" {
		return r.script(peer, p, ctx, nil)
	}
	result, err = r.invoke("_perform", str(p, "action"), args)
	select {
	case <-r.stop:
		return nil, &requestError{"conflict", "configuration reloaded during action", 409}
	default:
	}
	if r.L.Context().Err() != nil {
		return nil, &requestError{"timeout", "action exceeded 30 seconds", 408}
	}
	if failure, ok := err.(*lua.ApiError); ok {
		// Report the plugin location to the caller without exposing the
		// server's private configuration path or internal dispatch frames.
		message := failure.Object.String()
		if path, rest, ok := strings.Cut(message, ":"); ok && filepath.IsAbs(path) {
			message = filepath.Base(path) + ":" + rest
		}
		return nil, &requestError{"internal", message, 500}
	}
	if err != nil {
		return nil, err
	}
	m, _ := result.(M)
	// Older native desktops expect separate perform frames. Public clients
	// and current desktops consume client_actions from their own reply.
	if legacyDesktop {
		for _, v := range list(m, "queue") {
			a, _ := v.(M)
			peer.send(encoded(M{"type": "perform", "external": false, "action": a["action"], "args": a["args"]}))
		}
	}
	out := M{"client_actions": list(m, "queue")}
	if len(list(m, "queue")) == 0 {
		out["client_actions"] = []M{}
	}
	if v := m["result"]; v != nil && (v != true || strings.HasPrefix(str(p, "action"), "__key_")) {
		out["result"] = v
	}
	return out, nil
}
