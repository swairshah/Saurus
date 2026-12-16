package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// rex.exec.session uses the session's own detached terminal and shell. Keep
// the selected host fixed for the whole job, including capture and cleanup.
type sessionJob struct {
	sid  string
	call func(string, M) (M, error)
	wait func(string, time.Duration) (M, error)
}

func (r *Runtime) sessionCommand(L *lua.LState, argv []string, opts M) (M, error) {
	sid := str(opts, "session_id")
	if sid == "" {
		return nil, fmt.Errorf("session or terminal unavailable")
	}
	job := sessionJob{sid: sid}
	peer, frame := r.peer, r.frame
	switch {
	case r.public != nil:
		if _, err := r.public.attach(sid); err != nil {
			return nil, err
		}
		job.call, job.wait = r.public.call, r.public.waitExit
	case frame != nil && frame.routes.selected != "":
		name := frame.routes.selected
		job.call = func(method string, params M) (M, error) {
			cancel := r.stop
			// Once creation has been sent, a reload must not lose the ID
			// before we can close the temporary terminal.
			if method == "session.new_block" || method == "block.close" {
				cancel = nil
			}
			answer := r.callRoute(frame, name, method, params, cancel)
			if answer.err != nil {
				return nil, answer.err
			}
			value, ok := answer.value.(M)
			if !ok {
				return nil, fmt.Errorf("%s: invalid reply from %s", method, name)
			}
			return value, nil
		}
	default:
		if peer == nil {
			return nil, fmt.Errorf("no active client")
		}
		job.call = func(method string, params M) (M, error) {
			reply, err := r.d.call(peer, method, params)
			if err != nil {
				return nil, err
			}
			if data, ok := reply.(json.RawMessage); ok {
				var value M
				err = json.Unmarshal(data, &value)
				return value, err
			}
			value, ok := reply.(M)
			if !ok {
				return nil, fmt.Errorf("%s: invalid local reply", method)
			}
			return value, nil
		}
		job.wait = func(bid string, limit time.Duration) (M, error) {
			r.d.Lock()
			b := r.d.blocks[bid]
			r.d.Unlock()
			if b == nil {
				return nil, fmt.Errorf("command block closed")
			}
			timer := time.NewTimer(limit)
			defer timer.Stop()
			select {
			case <-b.done:
				return M{"exit_code": float64(b.ExitCode)}, nil
			case <-timer.C:
				return nil, fmt.Errorf("timeout")
			case <-peer.done:
				return nil, fmt.Errorf("client disconnected")
			case <-r.stop:
				return nil, fmt.Errorf("configuration reloaded")
			case <-r.d.stop:
				return nil, fmt.Errorf("server stopped")
			}
		}
	}
	if frame != nil && r.L == L {
		defer r.park(L)()
	}
	return job.run(argv, opts)
}

func (j sessionJob) terminal(bid, method string, args M) (M, error) {
	return j.call("block.method", M{"session_id": j.sid, "block_id": bid, "method": method, "args": args})
}

func (j sessionJob) run(argv []string, opts M) (M, error) {
	options := fields(opts, "cwd interactive")
	if key := str(opts, "block"); key != "" && str(options, "cwd") == "" {
		info, err := j.terminal(key, "process", M{})
		if err != nil {
			return nil, err
		}
		if cwd := first(str(obj(info, "foreground"), "cwd"), str(obj(info, "child"), "cwd")); cwd != "" {
			options["cwd"] = cwd
		}
	}
	env := M{"PAGER": "cat", "GIT_PAGER": "cat"}
	for name, value := range obj(opts, "env") {
		if value == false {
			value = nil
		}
		env[name] = value
	}
	args, err := envArgs(env)
	if err != nil {
		return nil, err
	}
	// Clear the startup banner from both the screen and scrollback. Restore
	// environment overrides after login, with all user input in argv.
	command := []any{"/bin/sh", "-c", `printf '\033[H\033[2J\033[3J'; exec /usr/bin/env "$@"`, "saurus-exec"}
	for _, part := range append(args, argv...) {
		command = append(command, part)
	}
	options["command"], options["env"] = command, env
	options["size"] = M{"columns": float64(250), "rows": float64(50)}
	options["exit"] = M{"on_completion": false}
	reply, err := j.call("session.new_block", M{"session_id": j.sid, "flavor": terminal + ".shell", "label": "exec", "options": options})
	if err != nil {
		return nil, err
	}
	bid := str(reply, "block_id")
	if bid == "" {
		return nil, fmt.Errorf("no command block returned")
	}
	defer j.call("block.close", M{"session_id": j.sid, "block_id": bid})
	timeout := time.Duration(clamp(num(opts, "timeout", 10), .001, 86400) * 1e9)
	wait := j.wait
	if wait == nil {
		wait = j.waitRemote
	}
	exit, err := wait(bid, timeout)
	timedOut := err != nil && err.Error() == "timeout"
	if err != nil && !timedOut {
		return nil, err
	}
	limit := int(clamp(num(opts, "max_bytes", 16<<20), 0, 64<<20))
	output, truncated, err := j.output(bid, limit)
	if err != nil {
		return nil, err
	}
	result := jobResult(int(num(exit, "exit_code", -1)), timedOut, truncated)
	result["output"] = output
	return result, nil
}

// Only the Mac client has the other server's event stream. Check the
// detached process through the same route without subscribing another client.
func (j sessionJob) waitRemote(bid string, limit time.Duration) (M, error) {
	end := time.Now().Add(limit)
	for delay := 25 * time.Millisecond; ; delay = min(250*time.Millisecond, delay*2) {
		status, err := j.terminal(bid, "process", M{})
		if err != nil {
			return nil, err
		}
		if exit, ok := status["last_exit"].(M); ok {
			return exit, nil
		}
		if !time.Now().Before(end) {
			return nil, fmt.Errorf("timeout")
		}
		time.Sleep(min(delay, time.Until(end)))
	}
}

func (j sessionJob) output(bid string, limit int) (string, bool, error) {
	chunk, err := j.terminal(bid, "format", M{"trim": true, "unwrap": true, "max_bytes": float64(min(512<<10, max(8, limit+1)))})
	if err != nil {
		return "", false, err
	}
	var out strings.Builder
	out.WriteString(str(chunk, "content"))
	total := int(num(chunk, "total", float64(out.Len())))
	for out.Len() < limit && out.Len() < total {
		next, e := j.terminal(bid, "blob_read", M{"id": chunk["id"], "offset": float64(out.Len()), "max_bytes": float64(512 << 10)})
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
