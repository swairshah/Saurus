package main

import (
	"fmt"
	"maps"
	"strings"
	"time"
)

// A do script is supplied by the CLI caller and runs in the CLI's VM.
// Server actions are requested by name. No remote script source is loaded.
func (r *publicClient) runLua(p M, cmd *doInvocation) (M, error) {
	ctx := M{"origin": "script"}
	if cmd != nil {
		ctx["origin"] = cmd.origin
		if cmd.origin == "cli" {
			ctx["origin"] = "api"
		}
	}
	scoped := str(p, "block_id") != "" || str(p, "session_id") != ""
	// Scoped scripts still receive server-wide events. Filter session
	// event frames against the explicit target in publishPublic.
	if flag(p, "all", false) || cmd != nil {
		if _, err := r.call("session.attach_all", M{"event_scope": "all"}); err != nil {
			return nil, err
		}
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
	vm := newRuntime(&Server{stop: r.closed})
	vm.public = r
	vm.peer = &Peer{done: r.closed}
	defer vm.L.Close()
	defer vm.finishWork()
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
	select {
	case r.events <- encoded(M{"name": name, "event": ev}):
	default:
	}
}

func (r *publicClient) actionParameters(p M) (M, error) {
	args := fields(p, "action args origin server servers")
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
func (r *publicClient) sessionCommand(sid string, argv []string, opts M) (M, error) {
	if _, e := r.attach(sid); e != nil {
		return nil, e
	}
	options := fields(opts, "cwd interactive env")
	if key := str(opts, "block"); key != "" && str(options, "cwd") == "" {
		p, err := r.terminal(sid, key, "process", M{})
		if err != nil {
			return nil, err
		}
		options["cwd"] = first(str(obj(p, "foreground"), "cwd"), str(obj(p, "child"), "cwd"))
	}
	options["command"] = argv
	options["exit"] = M{"on_completion": false}
	env := obj(options, "env")
	for k, v := range map[string]string{"PAGER": "cat", "GIT_PAGER": "cat"} {
		if env[k] == nil {
			env[k] = v
		}
	}
	options["env"] = env
	reply, err := r.call("session.new_block", M{"session_id": sid, "flavor": terminal + ".shell", "options": options})
	if err != nil {
		return nil, err
	}
	bid := str(reply, "block_id")
	if bid == "" {
		return nil, fmt.Errorf("no command block returned")
	}
	defer r.call("block.close", M{"session_id": sid, "block_id": bid})
	limit := time.Duration(clamp(num(opts, "timeout", 10), 0.001, 86400) * 1e9)
	finished, err := r.waitExit(bid, limit)
	timedOut := err != nil && err.Error() == "timeout"
	if err != nil && !timedOut {
		return nil, err
	}
	code := int(num(finished, "exit_code", -1))
	output, truncated, err := r.formatted(sid, bid, M{"format": "text"}, int(clamp(num(opts, "max_bytes", 16<<20), 0, 64<<20)))
	if err != nil {
		return nil, err
	}
	result := jobResult(code, timedOut, truncated)
	result["output"] = output
	return result, nil
}
func (r *publicClient) formatted(sid, bid string, args M, limit int) (string, bool, error) {
	args["max_bytes"] = 512 << 10
	chunk, err := r.terminal(sid, bid, "format", args)
	if err != nil {
		return "", false, err
	}
	var out strings.Builder
	out.WriteString(str(chunk, "content"))
	total := int(num(chunk, "total", float64(out.Len())))
	for out.Len() < limit && out.Len() < total {
		next, e := r.terminal(sid, bid, "blob_read", M{"id": chunk["id"], "offset": out.Len(), "max_bytes": 512 << 10})
		if e != nil {
			return "", false, e
		}
		data := str(next, "data")
		if data == "" {
			return "", false, fmt.Errorf("capture ended early")
		}
		out.WriteString(data)
	}
	text := out.String()
	if len(text) > limit {
		text = strings.ToValidUTF8(text[:limit], "")
	}
	return text, total > limit, nil
}
