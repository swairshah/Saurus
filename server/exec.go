package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	lua "github.com/yuin/gopher-lua"
	"golang.org/x/sys/unix"
)

// A Runtime owns a Lua VM. Readers enqueue callbacks and never enter that VM
// from subprocess goroutines. Even nested waits drain the same queue.
type outputChunk struct {
	stream *captureStream
	text   string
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
	s := out.stream
	if s.job.callbackErr != nil {
		return
	}
	// Report the first callback error through this handle's wait. Keep
	// draining both pipes so the command can exit and other jobs can run.
	if err := r.L.CallByParam(lua.P{Fn: s.callback, Protect: true}, lua.LString(out.text)); err != nil {
		s.job.callbackErr = fmt.Errorf("rex.exec: %s callback: %w", s.name, err)
	}
}

type captureStream struct {
	scope     *processScope
	job       *luaProcess
	name      string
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
		case s.scope.chunks <- outputChunk{s, string(p)}:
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
	cmd         *exec.Cmd
	stdin       io.WriteCloser
	stdinClosed bool
	done        chan struct{}
	result      M
	// Only the Lua thread dispatches callbacks and caches wait results.
	callbackErr error
	completed   lua.LValue
	detach      bool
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
	if r.canPark(L) {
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
			if p.callbackErr != nil {
				return push(L, nil, p.callbackErr)
			}
			if p.completed == nil {
				p.completed = toLua(L, p.result)
			}
			L.Push(p.completed)
			return 1
		}
		out, err := r.processEvent(L, p.done, nil, deadline)
		if err != nil {
			return push(L, nil, err)
		}
		if out.stream != nil {
			r.callback(out)
		}
	}
}

// Handles share one method table per VM. Resolve the receiver at call time so
// storing a method in a local variable doesn't bind it to the wrong process.
func processHandle(L *lua.LState) *luaProcess {
	if h, ok := L.Get(1).(*lua.LUserData); ok {
		if p, ok := h.Value.(*luaProcess); ok {
			return p
		}
	}
	L.RaiseError("rex.exec: call a handle's methods with a colon, as in h:wait()")
	return nil
}

func (r *Runtime) handle(L *lua.LState, p *luaProcess) int {
	const kind = "rex.exec.process"
	mt := L.GetTypeMetatable(kind)
	if mt == lua.LNil {
		methods := L.SetFuncs(L.NewTable(), map[string]lua.LGFunction{
			"running": func(L *lua.LState) int { return push(L, processHandle(L).running(), nil) },
			"wait":    r.handleWait,
			"write":   r.handleWrite,
			"close_stdin": func(L *lua.LState) int {
				job := processHandle(L)
				if job.stdin != nil {
					_ = job.stdin.Close()
					job.stdin = nil
					job.stdinClosed = true
				}
				return 0
			},
			"kill": handleKill,
		})
		mt = L.NewTypeMetatable(kind)
		L.SetField(mt, "__index", L.NewFunction(func(L *lua.LState) int {
			job := processHandle(L)
			if L.Get(2) == lua.LString("pid") {
				L.Push(lua.LNumber(job.cmd.Process.Pid))
			} else {
				L.Push(methods.RawGet(L.Get(2)))
			}
			return 1
		}))
	}
	h := L.NewUserData()
	h.Value = p
	L.SetMetatable(h, mt)
	L.Push(h)
	return 1
}

func (r *Runtime) handleWait(L *lua.LState) int {
	p := processHandle(L)
	if L.Get(2) == lua.LNil {
		return r.waitProcess(L, p, -1)
	}
	seconds, ok := L.Get(2).(lua.LNumber)
	if !ok {
		L.RaiseError("h:wait: seconds must be a number, got %s", L.Get(2).Type())
	}
	if !(seconds >= 0) {
		L.RaiseError("h:wait: seconds must be zero or more, got %s", strings.ToLower(seconds.String()))
	}
	return r.waitProcess(L, p, float64(seconds))
}

func (r *Runtime) handleWrite(L *lua.LState) int {
	p := processHandle(L)
	data := L.CheckString(2)
	if p.stdin == nil && !p.stdinClosed {
		return push(L, nil, errors.New("h:write: stdin is not open. Start the command with stdin = true to write to it"))
	}
	if p.stdinClosed || !p.running() {
		return push(L, nil, errors.New("h:write: stdin is closed"))
	}
	result := make(chan error, 1)
	go func(w io.Writer) { _, e := io.WriteString(w, data); result <- e }(p.stdin)
	for {
		out, e := r.processEvent(L, nil, result, nil)
		if out.stream == nil {
			if errors.Is(e, os.ErrClosed) {
				e = errors.New("h:write: stdin is closed")
			}
			return push(L, true, e)
		}
		r.callback(out)
	}
}

func handleKill(L *lua.LState) int {
	p := processHandle(L)
	sig := syscall.SIGTERM
	if L.Get(2) != lua.LNil {
		raw := L.CheckString(2)
		if n, err := strconv.ParseInt(raw, 10, 32); err == nil {
			if n < 0 {
				return push(L, nil, fmt.Errorf("h:kill: invalid signal number %d", n))
			}
			sig = syscall.Signal(n)
		} else {
			name := strings.TrimPrefix(strings.ToUpper(raw), "SIG")
			sig = unix.SignalNum("SIG" + name)
			if sig == 0 {
				return push(L, nil, fmt.Errorf("h:kill: unknown signal %q", raw))
			}
		}
	}
	if p.running() {
		if err := p.cmd.Process.Signal(sig); err != nil && !errors.Is(err, os.ErrProcessDone) {
			return push(L, nil, fmt.Errorf("h:kill: %w", err))
		}
	}
	return push(L, true, nil)
}

func commandFor(argv []string, options M) (*exec.Cmd, error) {
	cwd := str(options, "cwd")
	if cwd != "" {
		if _, e := os.Stat(cwd); e != nil {
			return nil, fmt.Errorf("%s: working directory: %w", argv[0], e)
		}
		absolute, e := filepath.Abs(cwd)
		if e != nil {
			return nil, fmt.Errorf("%s: working directory: %w", argv[0], e)
		}
		cwd = absolute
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
			return nil, fmt.Errorf("%s: executable file not found in PATH", binary)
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
	req, err := r.readExec(L, async, session)
	if err != nil {
		return push(L, nil, err)
	}
	argv, opts, callbacks := req.argv, req.opts, req.callbacks
	if session {
		result, err := r.sessionCommand(L, argv, opts)
		return push(L, result, err)
	}
	cmd, e := commandFor(argv, opts)
	if e != nil {
		return push(L, nil, e)
	}
	scope := r.scope()
	p := &luaProcess{cmd: cmd, done: make(chan struct{}), detach: flag(opts, "detach", false)}
	limit := 16 << 20
	captureOut := flag(opts, "stdout", true) && callbacks["stdout"] == nil
	captureErr := flag(opts, "stderr", true) && callbacks["stderr"] == nil
	out := &captureStream{scope: scope, job: p, name: "stdout", limit: limit, callback: callbacks["stdout"]}
	errOut := &captureStream{scope: scope, job: p, name: "stderr", limit: limit, callback: callbacks["stderr"]}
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
	if e != nil {
		if p.stdin != nil {
			p.stdin.Close()
		}
		return push(L, nil, fmt.Errorf("%s: %w", argv[0], e))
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
		code := cmd.ProcessState.ExitCode()
		p.result = jobResult(code, timedOut, out.truncated || errOut.truncated)
		if err != nil {
			p.result["ok"] = false
		}
		if captureOut {
			p.result["stdout"] = out.buf.String()
		}
		if captureErr {
			p.result["stderr"] = errOut.buf.String()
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
