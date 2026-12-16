package main

import (
	"fmt"
	"maps"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// Server IDs come from this client and have no meaning on another connection.
type actionRoutes struct {
	selected string
	labels   []string
	ids      map[string]string
}

func routesFor(p M) (actionRoutes, error) {
	v := actionRoutes{selected: str(p, "server"), ids: map[string]string{}}
	entries, ok := p["servers"].([]any)
	if p["servers"] != nil && !ok {
		return v, badRequest("servers must be an array")
	}
	for _, value := range entries {
		entry, _ := value.(M)
		name, id := str(entry, "name"), str(entry, "id")
		if name == "" || id == "" || v.ids[name] != "" {
			return v, badRequest("each server needs a unique name and an ID")
		}
		v.ids[name] = id
		v.labels = append(v.labels, name)
	}
	if name := str(p, "server"); name != "" {
		if v.ids[name] == "" {
			return v, badRequest("unknown server " + name)
		}
		// The period in a Lua shortcut such as cmd+. is a literal key.
		if name := str(p, "action"); strings.Contains(name, ".") && !strings.HasPrefix(name, "__key_") {
			return v, badRequest("a block action must run on its own server")
		}
		if str(p, "block_id") != "" && str(p, "session_id") == "" {
			return v, badRequest("block_id requires session_id")
		}
	}
	return v, nil
}

type routeResult struct {
	value any
	err   error
}

func (r *Runtime) routedRPC(L *lua.LState, name, method string, args M) int {
	frame := r.frame
	if frame == nil || frame.routes.ids[name] == "" || r.L != L {
		return push(L, nil, fmt.Errorf("unknown server %q", name))
	}
	if method == "block.method" && str(args, "creator_name") != "" {
		method = str(args, "creator_name") + "." + str(args, "method")
		args = fields(args, "args block_id session_id")
		body := maps.Clone(obj(args, "args"))
		delete(body, "block_id")
		delete(body, "session_id")
		args["args"] = body
	}
	started := time.Now()
	resume := r.park(L)
	answer := r.callRoute(frame, name, method, args, r.stop)
	frame.left -= time.Since(started)
	resume()
	select {
	case <-r.stop:
		L.RaiseError("configuration reloaded during action")
	default:
	}
	if frame.left <= 0 {
		frame.cancel()
		L.RaiseError("action timed out")
	}
	return push(L, answer.value, answer.err)
}

// The action stack is parked for the duration of a routed call. Use only
// the saved frame, since another action may now be running on the same VM.
func (r *Runtime) callRoute(frame *actionFrame, name, method string, args M, cancel <-chan struct{}) routeResult {
	peer, d := frame.caller, r.d
	done := make(chan routeResult, 1)
	d.Lock()
	if peer.routes == nil {
		peer.routes = map[string]chan routeResult{}
	}
	id := peer.nextCall()
	peer.routes[id] = done
	d.direct(peer, "client_call_requested", M{"call_id": id, "method": method, "args": args, "server": frame.routes.ids[name]})
	d.Unlock()
	timer := time.NewTimer(min(frame.left, 10*time.Second))
	var answer routeResult
	select {
	case answer = <-done:
	case <-timer.C:
		answer.err = fmt.Errorf("call to %s timed out", name)
	case <-peer.done:
		answer.err = fmt.Errorf("client disconnected")
	case <-d.stop:
		answer.err = fmt.Errorf("server stopped")
	case <-cancel:
		answer.err = fmt.Errorf("configuration reloaded")
	}
	timer.Stop()
	d.Lock()
	delete(peer.routes, id)
	d.Unlock()
	return answer
}
func replyRoute(p *Peer, id string, value any, fail M) (M, error) {
	result := routeResult{value: value}
	if fail != nil {
		msg := str(fail, "message")
		if msg == "" || str(fail, "code") == "" {
			return nil, badRequest("a failed call needs a code and message")
		}
		result.err = fmt.Errorf("%s", msg)
	}
	p.routes[id] <- result
	delete(p.routes, id)
	return M{}, nil
}
