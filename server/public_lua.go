package main

import (
	"maps"
	"strings"
)

// A do script is supplied by the CLI caller and runs in the CLI's VM.
// Server actions are requested by name. No remote script source is loaded.
func (r *publicClient) runLua(p M, cmd *doInvocation) (M, error) {
	ctx := M{"origin": "script"}
	var file string
	if cmd != nil {
		file = cmd.scriptFile
		ctx["origin"] = cmd.origin
		if cmd.origin == "cli" {
			ctx["origin"] = "api"
		}
	}
	vm := newRuntimeAt(&Server{stop: r.closed}, file)
	vm.public = r
	vm.peer = &Peer{done: r.closed}
	defer vm.L.Close()
	defer vm.finishWork()
	defer func() { r.mu.Lock(); r.script = nil; r.mu.Unlock() }()

	// The CLI has its own connection. The first session.attach can deliver
	// client_connected before its reply, while resolving a label or block.
	// Queue it for rex.wait and rex.on just like subsequent events. A shared
	// bridge must wait until the script's session filter is known.
	scoped := str(p, "block_id") != "" || str(p, "session_id") != ""
	if cmd != nil && scoped {
		r.mu.Lock()
		r.script = vm
		r.mu.Unlock()
	}
	if scoped || (cmd == nil && !flag(p, "all", false)) {
		sid, _, bid, err := r.scope(p)
		if err != nil && scoped {
			return nil, err
		}
		if err == nil {
			ctx["session_id"] = sid
			if bid != "" && (cmd == nil || str(p, "block_id") != "") {
				ctx["block_id"] = bid
			}
		}
	}
	if cmd != nil && str(p, "client_id") != "" {
		ctx["client_id"] = p["client_id"]
	} else if key := str(p, "client_id"); key != "" {
		t, e := r.target(key, "client", "", "")
		if e != nil {
			return nil, e
		}
		ctx["client_id"] = t["client_id"]
	}
	r.mu.Lock()
	if !flag(p, "all", false) {
		vm.eventSession = str(ctx, "session_id")
	}
	r.script = vm
	r.mu.Unlock()
	if _, err := vm.invoke("_context", ctx, obj(p, "args")); err != nil {
		return nil, err
	}
	result, err := vm.script(vm.peer, p, ctx, cmd)
	if err != nil {
		return nil, err
	}
	out, _ := result.(M)
	return out, nil
}

// Preserve the wire payload alongside the fields available directly to Lua.
// Server-wide events have no implicit session, even for a scoped listener.
func (r *Runtime) publishPublic(sid, name string, raw M, sessionEvent bool) {
	ev := maps.Clone(raw)
	ev["source"], ev["type"], ev["payload"] = "server", name, raw
	if sessionEvent {
		if r.eventSession != "" && r.eventSession != sid {
			return
		}
		ev["source"], ev["session_id"] = "session", sid
		// Saurus includes the session ID in some inner event frames.
		if _, ok := raw["session_id"]; ok {
			payload := maps.Clone(raw)
			delete(payload, "session_id")
			ev["payload"] = payload
		}
	}
	if name == "block_event" {
		payload := obj(raw, "payload")
		ev["payload"] = payload
		for k, v := range payload {
			if _, present := ev[k]; !present {
				ev[k] = v
			}
		}
		if creator, ok := strings.CutPrefix(str(raw, "creator_name"), "com.superlogical."); ok {
			name = creator + "." + str(raw, "name")
		}
	}
	r.events.publish(encoded(M{"name": name, "event": ev}))
}

func (r *publicClient) actionParameters(p M) (M, error) {
	args := fields(p, "action args origin server servers")
	// Old Saurus servers also pushed each command to an arbitrary GUI.
	// Direct that legacy copy to the CLI itself, which ignores push frames.
	// The reply still goes through normal target selection and client.perform.
	if r.legacyActionCaller != "" {
		args["client_id"] = r.legacyActionCaller
	}
	if str(p, "server") != "" {
		maps.Copy(args, fields(p, "session_id block_id"))
		return args, nil
	}
	if str(p, "session_id") != "" || str(p, "block_id") != "" {
		sid, _, bid, e := r.scope(p)
		if e != nil {
			return nil, e
		}
		args["session_id"] = sid
		if bid != "" {
			args["block_id"] = bid
		}
	}
	return args, nil
}
func (r *publicClient) namedAction(p M) (M, error) {
	args, err := r.actionParameters(p)
	if err != nil {
		return nil, err
	}
	return r.call("client.action", args)
}
