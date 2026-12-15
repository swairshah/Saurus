package main

import (
	"fmt"
	"strings"
	"time"
)

// Subscribe before resolving the target so closure and exit notifications
// cannot fall into the gap between the initial inspection and the first wait.
func (r *publicClient) waitResource(key string, opts map[string]string) (M, error) {
	if key == "" {
		return nil, fmt.Errorf("missing wait target")
	}
	var timeout <-chan time.Time
	if s := opts["--for"]; s != "" {
		dur, e := time.ParseDuration(s)
		if e != nil || dur <= 0 {
			return nil, fmt.Errorf("expected a positive --for duration")
		}
		timer := time.NewTimer(dur)
		defer timer.Stop()
		timeout = timer.C
	}
	if _, e := r.call("session.attach_all", M{"event_scope": "all"}); e != nil {
		return nil, e
	}
	scope, w := first(opts["-s"], opts["--session"]), first(opts["-w"], opts["--window"])
	kinds := "session,window,block"
	if scope != "" {
		kinds = "window,block"
	}
	if w != "" {
		kinds = "block"
	}
	target, err := r.target(key, kinds, scope, w)
	if err != nil {
		if strings.Contains(err.Error(), "not_found") {
			return nil, exitStatus(3)
		}
		return nil, err
	}
	sid, wid, bid := str(target, "session_id"), str(target, "window_id"), str(target, "block_id")
	if _, e := r.attach(sid); e != nil {
		return nil, e
	}
	for {
		r.mu.Lock()
		exit := r.exits[bid]
		r.mu.Unlock()
		if exit != nil {
			return exit, nil
		}
		if bid != "" {
			proc, e := r.terminal(sid, bid, "process", M{})
			if result := obj(proc, "last_exit"); e == nil && len(result) > 0 && len(obj(proc, "child")) == 0 {
				return result, nil
			}
			if e != nil {
				v, err := r.call("session.list_blocks", M{"session_id": sid})
				if err != nil || findRow(v, "blocks", "block_id", bid) == nil {
					r.mu.Lock()
					exit = r.exits[bid]
					r.mu.Unlock()
					if exit != nil {
						return exit, nil
					}
					return M{"block_id": bid, "reason": "closed"}, nil
				}
			}
		} else if wid != "" {
			v, e := r.call("session.view", M{"session_id": sid})
			if e != nil || windowFor(v, wid) == nil {
				return M{"window_id": wid}, nil
			}
		} else {
			v, e := r.call("session.list", M{})
			if e != nil {
				return nil, e
			}
			if findRow(v, "sessions", "session_id", sid) == nil {
				return M{"session_id": sid}, nil
			}
		}
		select {
		case <-r.closed:
			return nil, r.readError
		case <-timeout:
			return nil, fmt.Errorf("timeout")
		case <-r.changed:
		}
	}
}
