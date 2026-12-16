package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/charmbracelet/x/ansi"
	"github.com/creack/pty"
	lua "github.com/yuin/gopher-lua"
	"golang.org/x/sys/unix"
)

// A Runtime owns a Lua VM. Readers enqueue callbacks and never enter that VM
// from subprocess goroutines. Even nested waits drain the same queue.
type outputChunk struct {
	fn   *lua.LFunction
	text string
}
type processScope struct {
	jobs     []*luaProcess
	chunks   chan outputChunk
	finished chan struct{}
}

func (r *Runtime) scope() *processScope {
	if r.work == nil {
		r.work = &processScope{chunks: make(chan outputChunk, 64), finished: make(chan struct{})}
	}
	return r.work
}
func (r *Runtime) finishWork() {
	if r.work == nil {
		return
	}
	close(r.work.finished)
	for _, job := range r.work.jobs {
		if !job.detach {
			job.stop()
		}
	}
	r.work = nil
}
func (r *Runtime) callback(out outputChunk) {
	if err := r.L.CallByParam(lua.P{Fn: out.fn, Protect: true}, lua.LString(out.text)); err != nil {
		r.L.RaiseError("command output: %v", err)
	}
}

type captureStream struct {
	scope     *processScope
	callback  *lua.LFunction
	buf       bytes.Buffer
	limit     int
	truncated bool
}

func (s *captureStream) Write(p []byte) (int, error) {
	n := len(p)
	if s.callback != nil {
		select {
		case <-s.scope.finished:
			return n, nil
		case s.scope.chunks <- outputChunk{s.callback, string(p)}:
		}
	} else {
		left := s.limit - s.buf.Len()
		if left < n {
			s.truncated = true
			p = p[:left]
		}
		s.buf.Write(p)
	}
	return n, nil
}

type luaProcess struct {
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	done   chan struct{}
	result M
	detach bool
}

func (p *luaProcess) running() bool {
	select {
	case <-p.done:
		return false
	default:
		return true
	}
}
func (p *luaProcess) stop() {
	if !p.running() {
		return
	}
	_ = p.cmd.Process.Signal(syscall.SIGTERM)
	go func() {
		select {
		case <-p.done:
		case <-time.After(2 * time.Second):
			p.cmd.Process.Kill()
		}
	}()
}

// Only one Lua stack may run at once. A command can wait for I/O without
// owning that stack, but the connection keeps its ordered request slot.
// Capture all mutable runtime fields before parking and resume before
// invoking any output callbacks.
func (r *Runtime) processEvent(L *lua.LState, done <-chan struct{}, written <-chan error, deadline <-chan time.Time) (outputChunk, error) {
	chunks := r.scope().chunks
	var disconnected <-chan struct{}
	if r.peer != nil {
		disconnected = r.peer.done
	}
	if r.frame != nil && r.L == L {
		defer r.park(L)()
	}
	select {
	case chunk := <-chunks:
		return chunk, nil
	case <-done:
		return outputChunk{}, nil
	case err := <-written:
		return outputChunk{}, err
	case <-deadline:
		return outputChunk{}, fmt.Errorf("timeout")
	case <-disconnected:
		return outputChunk{}, fmt.Errorf("client disconnected")
	case <-r.stop:
		return outputChunk{}, fmt.Errorf("configuration reloaded")
	case <-r.d.stop:
		return outputChunk{}, fmt.Errorf("server stopped")
	}
}

func (r *Runtime) waitProcess(L *lua.LState, p *luaProcess, timeout float64) int {
	var deadline <-chan time.Time
	if timeout >= 0 {
		timer := time.NewTimer(time.Duration(clamp(timeout, 0, 1e9) * 1e9))
		defer timer.Stop()
		deadline = timer.C
	}
	scope := r.scope()
	for {
		if !p.running() {
			n := len(scope.chunks)
			for i := 0; i < n; i++ {
				select {
				case out := <-scope.chunks:
					r.callback(out)
				default:
				}
			}
			return push(L, p.result, nil)
		}
		out, err := r.processEvent(L, p.done, nil, deadline)
		if err != nil {
			return push(L, nil, err)
		}
		if out.fn != nil {
			r.callback(out)
		}
	}
}
func (r *Runtime) handle(L *lua.LState, p *luaProcess) int {
	h := L.NewTable()
	h.RawSetString("pid", lua.LNumber(p.cmd.Process.Pid))
	method := func(name string, fn lua.LGFunction) { h.RawSetString(name, L.NewFunction(fn)) }
	method("running", func(L *lua.LState) int { return push(L, p.running(), nil) })
	method("wait", func(L *lua.LState) int { return r.waitProcess(L, p, float64(L.OptNumber(2, -1))) })
	method("write", func(L *lua.LState) int {
		if p.stdin == nil {
			return push(L, nil, fmt.Errorf("h:write: stdin is closed"))
		}
		data := L.CheckString(2)
		result := make(chan error, 1)
		go func(w io.Writer) { _, e := io.WriteString(w, data); result <- e }(p.stdin)
		for {
			out, e := r.processEvent(L, nil, result, nil)
			if out.fn == nil {
				return push(L, true, e)
			}
			r.callback(out)
		}
	})
	method("close_stdin", func(L *lua.LState) int {
		if p.stdin != nil {
			_ = p.stdin.Close()
			p.stdin = nil
		}
		return 0
	})
	method("kill", func(L *lua.LState) int {
		sig := syscall.SIGTERM
		switch v := L.Get(2).(type) {
		case *lua.LNilType:
		case lua.LString:
			name := strings.TrimPrefix(strings.ToUpper(string(v)), "SIG")
			sig = unix.SignalNum("SIG" + name)
		case lua.LNumber:
			sig = syscall.Signal(v)
		default:
			return push(L, nil, fmt.Errorf("invalid signal"))
		}
		if sig <= 0 || unix.SignalName(sig) == "" {
			return push(L, nil, fmt.Errorf("invalid signal"))
		}
		return push(L, true, p.cmd.Process.Signal(sig))
	})
	L.Push(h)
	return 1
}

func commandFor(argv []string, options M) (*exec.Cmd, error) {
	cwd := expand(str(options, "cwd"))
	if cwd != "" && !filepath.IsAbs(cwd) {
		var e error
		cwd, e = filepath.Abs(cwd)
		if e != nil {
			return nil, e
		}
	}
	env := map[string]string{}
	if !flag(options, "clear_env", false) {
		for _, kv := range os.Environ() {
			k, v, _ := strings.Cut(kv, "=")
			env[k] = v
		}
		for k, v := range rexdContext(argv[0]) {
			env[k] = v
		}
		if cwd != "" {
			env["PWD"] = cwd
		}
	}
	for k, v := range obj(options, "env") {
		if k == "" || strings.ContainsAny(k, "=\x00") {
			return nil, fmt.Errorf("invalid environment key")
		}
		if v == false {
			delete(env, k)
		} else {
			env[k] = fmt.Sprint(v)
		}
	}
	binary := argv[0]
	if !strings.Contains(binary, "/") {
		found := ""
		for _, dir := range filepath.SplitList(env["PATH"]) {
			if !filepath.IsAbs(dir) {
				continue
			}
			file := filepath.Join(dir, binary)
			if info, e := os.Stat(file); e == nil && info.Mode().IsRegular() && info.Mode()&0111 != 0 {
				found = file
				break
			}
		}
		if found == "" {
			return nil, fmt.Errorf("%s: command not found", binary)
		}
		binary = found
	}
	cmd := exec.Command(binary, argv[1:]...)
	cmd.Args[0] = argv[0]
	cmd.Dir = cwd
	cmd.Env = []string{}
	for k, v := range env {
		cmd.Env = append(cmd.Env, k+"="+v)
	}
	cmd.WaitDelay = 2 * time.Second
	return cmd, nil
}

// Lua scripts distinguish an absent key from a field set to false.
func jobResult(code int, timedOut, truncated bool) M {
	result := M{"code": code, "ok": code == 0 && !timedOut}
	if timedOut {
		result["timed_out"] = true
	}
	if truncated {
		result["truncated"] = true
	}
	return result
}

func (r *Runtime) runProcess(L *lua.LState, async, session bool) int {
	args := L.CheckTable(1)
	argv := []string{}
	for i := 1; i <= args.Len(); i++ {
		arg, ok := args.RawGetInt(i).(lua.LString)
		if !ok {
			return push(L, nil, fmt.Errorf("expected a list of strings"))
		}
		argv = append(argv, string(arg))
	}
	if len(argv) == 0 || argv[0] == "" {
		return push(L, nil, fmt.Errorf("empty command"))
	}
	opts := M{}
	callbacks := map[string]*lua.LFunction{}
	if L.Get(2) != lua.LNil {
		L.CheckTable(2).ForEach(func(k, v lua.LValue) {
			key := k.String()
			if fn, ok := v.(*lua.LFunction); ok && (key == "stdout" || key == "stderr") {
				callbacks[key] = fn
			} else {
				opts[key] = fromLua(v, 0)
			}
		})
	}
	marker := ""
	if session {
		sid := str(opts, "session_id")
		if sid == "" {
			sid, _ = fromLua(L.GetField(L.GetGlobal("rex"), "session_id"), 0).(string)
		}
		if r.public != nil {
			result, err := r.public.sessionCommand(sid, argv, opts)
			return push(L, result, err)
		}
		r.d.Lock()
		s := r.d.session(sid)
		cwd := home()
		key := str(opts, "block")
		if b := r.d.blocks[key]; b != nil && s != nil && b.Session == s.ID && b.Creator == terminal {
			cwd = b.Cwd
		} else if key != "" {
			s = nil
		}
		r.d.Unlock()
		if s == nil || sid == "" {
			return push(L, nil, fmt.Errorf("session or terminal unavailable"))
		}
		opts["cwd"] = first(str(opts, "cwd"), cwd)
		if opts["timeout"] == nil {
			opts["timeout"] = float64(10)
		}
		env := obj(opts, "env")
		for k, v := range map[string]string{"PAGER": "cat", "GIT_PAGER": "cat", "TERM": "xterm-256color"} {
			if _, ok := env[k]; !ok {
				env[k] = v
			}
		}
		opts["env"] = env
		marker = id("saurus-start")
		var err error
		argv, err = shellCommand("", argv, opts, marker)
		if err != nil {
			return push(L, nil, err)
		}
	}
	cmd, e := commandFor(argv, opts)
	if e != nil {
		return push(L, nil, e)
	}
	scope := r.scope()
	p := &luaProcess{cmd: cmd, done: make(chan struct{}), detach: flag(opts, "detach", false)}
	limit := 16 << 20
	if session {
		limit = int(clamp(num(opts, "max_bytes", float64(limit)), 0, 64<<20))
	}
	captureOut := flag(opts, "stdout", true) && callbacks["stdout"] == nil
	captureErr := flag(opts, "stderr", true) && callbacks["stderr"] == nil
	out := &captureStream{scope: scope, limit: limit, callback: callbacks["stdout"]}
	errOut := &captureStream{scope: scope, limit: limit, callback: callbacks["stderr"]}
	var term *os.File
	if session {
		term, e = pty.StartWithSize(cmd, &pty.Winsize{Cols: 100, Rows: 30})
	} else {
		if flag(opts, "stdin", false) {
			p.stdin, e = cmd.StdinPipe()
		} else {
			cmd.Stdin = strings.NewReader(str(opts, "stdin"))
		}
		if e != nil {
			return push(L, nil, e)
		}
		if flag(opts, "stdout", true) {
			cmd.Stdout = out
		} else {
			cmd.Stdout = io.Discard
		}
		if flag(opts, "stderr", true) {
			cmd.Stderr = errOut
		} else {
			cmd.Stderr = io.Discard
		}
		e = cmd.Start()
	}
	if e != nil {
		if p.stdin != nil {
			p.stdin.Close()
		}
		return push(L, nil, e)
	}
	scope.jobs = append(scope.jobs, p)
	timeout := num(opts, "timeout", 0)
	go func() {
		defer close(p.done)
		var timer *time.Timer
		var fire <-chan time.Time
		if timeout > 0 {
			timer = time.NewTimer(time.Duration(clamp(timeout, 0, 1e9) * 1e9))
			defer timer.Stop()
			fire = timer.C
		}
		var drained chan struct{}
		if term != nil {
			drained = make(chan struct{})
			go func() { io.Copy(&afterStartup{target: out, marker: []byte(marker)}, term); close(drained) }()
		}
		waited := make(chan error, 1)
		go func() { waited <- cmd.Wait() }()
		timedOut := false
		var err error
		select {
		case err = <-waited:
		case <-fire:
			timedOut = true
			p.stop()
			err = <-waited
		}
		if term != nil {
			select {
			case <-drained:
			case <-time.After(300 * time.Millisecond):
				term.Close()
				<-drained
			}
			term.Close()
		}
		code := cmd.ProcessState.ExitCode()
		p.result = jobResult(code, timedOut, out.truncated || errOut.truncated)
		if err != nil {
			p.result["ok"] = false
		}
		if session {
			output := strings.ReplaceAll(ansi.Strip(out.buf.String()), "\r\n", "\n")
			if out.truncated {
				output = strings.ToValidUTF8(output, "")
			}
			p.result["output"] = output
		} else {
			if captureOut {
				p.result["stdout"] = out.buf.String()
			}
			if captureErr {
				p.result["stderr"] = errOut.buf.String()
			}
		}
		if st, ok := cmd.ProcessState.Sys().(syscall.WaitStatus); ok && st.Signaled() {
			p.result["signal"] = unix.SignalName(st.Signal())
		}
		if err != nil && !errors.As(err, new(*exec.ExitError)) {
			p.result["error"] = err.Error()
		}
	}()
	if !async {
		return r.waitProcess(L, p, -1)
	}
	return r.handle(L, p)
}
