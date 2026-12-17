package main

// A plugin is an explicitly trusted local executable. Its startup descriptor
// names a private socket, independent of the main server's control socket.
import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

const pluginTimeout = 4 * time.Second

type pluginConnection struct {
	draining     bool // protected by the server lock
	cmd          *exec.Cmd
	ws           *websocket.Conn
	queue        chan pluginRequest
	events       chan M
	done, exited chan struct{}
	once         sync.Once
}

type pluginRequest struct {
	method string
	body   json.RawMessage
	result chan routeResult
}

func pluginDial(ctx context.Context, info M) (*websocket.Conn, error) {
	network, addr := str(info, "network"), str(info, "addr")
	switch network {
	case "unix":
		if !filepath.IsAbs(addr) {
			return nil, errors.New("plugin socket must be absolute")
		}
	case "tcp", "tcp4", "tcp6":
		host, _, err := net.SplitHostPort(addr)
		if err != nil || !net.ParseIP(host).IsLoopback() {
			return nil, errors.New("plugin address must be loopback")
		}
	default:
		return nil, errors.New("unsupported plugin transport")
	}
	endpoint, e := url.Parse(str(info, "base_url"))
	if e != nil || endpoint.Scheme != "http" || endpoint.Host == "" || endpoint.User != nil || endpoint.RawQuery != "" || endpoint.Fragment != "" {
		return nil, errors.New("invalid plugin base URL")
	}
	endpoint.Scheme = "ws"
	dialer := websocket.Dialer{Subprotocols: []string{controlProtocol}, HandshakeTimeout: pluginTimeout, NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	}}
	ws, _, e := dialer.DialContext(ctx, endpoint.JoinPath("api/control").String(), nil)
	if e != nil {
		return nil, e
	}
	ws.SetReadLimit(maxMessageBytes)
	deadline, _ := ctx.Deadline()
	ws.SetReadDeadline(deadline)
	ws.SetWriteDeadline(deadline)
	var welcome M
	e = ws.WriteJSON(M{"type": "hello", "api_revision": apiRevision})
	if e == nil {
		e = ws.ReadJSON(&welcome)
	}
	if e != nil || str(welcome, "type") != "welcome" || ws.Subprotocol() != controlProtocol {
		ws.Close()
		return nil, errors.New("invalid block plugin handshake")
	}
	ws.SetReadDeadline(time.Time{})
	return ws, nil
}

func launchPlugin(spec pluginSpec) (*pluginConnection, []M, error) {
	ctx, cancel := context.WithTimeout(context.Background(), pluginTimeout)
	defer cancel()
	r, w, err := os.Pipe()
	if err != nil {
		return nil, nil, err
	}
	defer r.Close()
	defer w.Close()
	cmd := exec.Command(spec.program, spec.args...)
	cmd.Env = append(os.Environ(), spec.env...)
	if len(spec.settings) > 0 {
		cmd.Env = append(cmd.Env, "REX_BLOCKSERVER_SETTINGS="+string(encoded(spec.settings)))
	}
	cmd.Env = append(cmd.Env, "REX_BLOCKSERVER_INFO_FD=3")
	cmd.ExtraFiles = []*os.File{w}
	if err = cmd.Start(); err != nil {
		return nil, nil, err
	}
	w.Close()
	c := &pluginConnection{cmd: cmd, queue: make(chan pluginRequest, 256), events: make(chan M, 128), done: make(chan struct{}), exited: make(chan struct{})}
	go func() { _ = cmd.Wait(); close(c.exited) }()
	ready := false
	defer func() {
		if !ready {
			c.stop()
		}
	}()
	deadline, _ := ctx.Deadline()
	if err = r.SetReadDeadline(deadline); err != nil {
		return nil, nil, err
	}
	line, err := bufio.NewReader(io.LimitReader(r, 65537)).ReadBytes('\n')
	var info M
	if err != nil && err != io.EOF || len(line) > 65536 || json.Unmarshal(line, &info) != nil {
		return nil, nil, errors.New("plugin did not report connection information")
	}
	c.ws, err = pluginDial(ctx, info)
	if err != nil {
		return nil, nil, err
	}
	go c.run()
	res, err := c.call("block_creator.list", nil)
	if err != nil {
		return nil, nil, err
	}
	payload, _ := res.(M)
	creators, err := pluginCreators(payload)
	if err != nil {
		return nil, nil, err
	}
	ready = true
	return c, creators, nil
}

func (c *pluginConnection) stop() {
	if c == nil {
		return
	}
	c.once.Do(func() {
		close(c.done)
		if c.ws != nil {
			c.ws.Close()
		}
		_ = c.cmd.Process.Signal(syscall.SIGTERM)
		go func() {
			select {
			case <-c.exited:
			case <-time.After(600 * time.Millisecond):
				_ = c.cmd.Process.Kill()
			}
		}()
	})
}
func (c *pluginConnection) alive() bool {
	if c == nil {
		return false
	}
	select {
	case <-c.done:
		return false
	case <-c.exited:
		return false
	default:
		return true
	}
}
func pluginOffline() error { return &requestError{"plugin_crashed", "block plugin is offline", 503} }

// One writer preserves lifecycle order. A separate reader accepts unsolicited
// events while no request is outstanding. Never replay a mutating request.
func (c *pluginConnection) run() {
	defer c.stop()
	responses := make(chan M, 1)
	go func() {
		defer c.stop()
		for {
			var msg M
			if c.ws.ReadJSON(&msg) != nil {
				return
			}
			switch str(msg, "type") {
			case "event":
				select {
				case c.events <- obj(msg, "payload"):
				default:
					return
				}
			case "response":
				select {
				case responses <- msg:
				default:
					return
				}
			}
		}
	}()
	for serial := 1; ; serial++ {
		var q pluginRequest
		select {
		case <-c.done:
			return
		case <-c.exited:
			return
		case q = <-c.queue:
		}
		if q.method == "" {
			q.result <- routeResult{}
			continue
		}
		id := fmt.Sprintf("control-%d", serial)
		req := M{"type": "request", "id": id, "method": q.method}
		if len(q.body) > 0 {
			req["payload"] = q.body
		}
		c.ws.SetWriteDeadline(time.Now().Add(pluginTimeout))
		if c.ws.WriteJSON(req) != nil {
			return
		}
		var resp M
		select {
		case <-c.done:
			return
		case <-c.exited:
			return
		case <-time.After(pluginTimeout):
			return
		case resp = <-responses:
		}
		if str(resp, "id") != id {
			return
		}
		if q.result == nil {
			continue
		}
		result := routeResult{value: resp["payload"]}
		if result.value == nil {
			result.value = M{}
		}
		if fail := obj(resp, "error"); len(fail) > 0 {
			result.err = &requestError{first(str(fail, "code"), "plugin_error"), first(str(fail, "message"), "block plugin error"), int(num(fail, "status", 500))}
		}
		q.result <- result
	}
}

func (c *pluginConnection) enqueue(method string, p M, reply chan routeResult) error {
	if !c.alive() {
		return pluginOffline()
	}
	q := pluginRequest{method: method, result: reply}
	if p != nil {
		q.body = encoded(p)
	}
	select {
	case c.queue <- q:
		return nil
	default:
		return &requestError{"busy", "plugin request queue full", 429}
	}
}
func (c *pluginConnection) call(method string, p M) (any, error) {
	reply := make(chan routeResult, 1)
	if err := c.enqueue(method, p, reply); err != nil {
		return nil, err
	}
	return c.wait(reply)
}
func (c *pluginConnection) wait(reply chan routeResult) (any, error) {
	select {
	case <-c.done:
		return nil, pluginOffline()
	case <-time.After(pluginTimeout):
		c.stop()
		return nil, &requestError{"timeout", "plugin request timed out", 504}
	case res := <-reply:
		return res.value, res.err
	}
}

func pluginCreators(payload M) ([]M, error) {
	var creators []M
	seen := map[string]bool{}
	for _, row := range asMaps(payload, "creators") {
		name := str(row, "name")
		if !validPluginName(name) || seen[name] || strings.HasPrefix(name, "com.superlogical.") || !strings.Contains(name, ".") {
			return nil, errors.New("invalid or duplicate plugin creator")
		}
		seen[name] = true
		decl := fields(row, "name title description")
		api := M{}
		for _, kind := range []string{"methods", "events"} {
			set := M{}
			for key, v := range obj(obj(row, "api"), kind) {
				item, ok := v.(M)
				if !ok || !validPluginName(key) {
					return nil, errors.New("invalid plugin API member")
				}
				set[key] = fields(item, "description input_schema output_schema payload_schema")
			}
			if len(set) > 0 {
				api[kind] = set
			}
		}
		decl["api"] = api
		flavors := []M{}
		for _, f := range asMaps(row, "flavors") {
			short := str(f, "name")
			if !validPluginName(short) || str(f, "flavor") != name+"."+short || seen[str(f, "flavor")] {
				return nil, errors.New("invalid or duplicate plugin flavor")
			}
			seen[str(f, "flavor")] = true
			flavors = append(flavors, fields(f, "name flavor title description options_schema"))
		}
		if len(flavors) == 0 {
			return nil, errors.New("plugin creator has no flavors")
		}
		decl["flavors"] = flavors
		creators = append(creators, decl)
	}
	if len(creators) == 0 {
		return nil, errors.New("plugin did not register any creators")
	}
	return creators, nil
}
