package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const version = "0.1.0"

func socketPath() string {
	return first(os.Getenv("SAURUS_SOCKET"), filepath.Join(stateDir(), "server.sock"))
}

type Peer struct {
	remote   *transportPeer
	script   *Runtime
	ID       string `json:"client_id"`
	Label    string `json:"label"`
	Info     M      `json:"client"`
	conn     *websocket.Conn
	out      chan []byte
	done     chan struct{}
	watch    map[string]*Block
	gui      bool
	joined   time.Time
	attached map[string]bool
	scope    string
}

func (p *Peer) principal() string {
	if p != nil && p.remote != nil {
		return p.remote.principal
	}
	return "local"
}
func (p *Peer) send(data []byte) {
	if p.out == nil {
		return
	}
	select {
	case p.out <- data:
	default:
		p.conn.Close()
	}
}
func (d *Server) snapshot() M {
	return M{"type": "state", "state": d.State, "config": d.config.meta, "config_error": d.configError, "seq": d.seq}
}
func closedEvent(sid string, b *Block, reason string) M {
	return M{"session_id": sid, "block_id": b.ID, "reason": reason, "creator_name": b.Creator, "label": b.Label, "flavor": b.Flavor}
}
func (d *Server) event(name string, data M) {
	if d.wake != nil {
		close(d.wake)
		d.wake = nil
	}
	d.seq++
	transient := strings.HasPrefix(name, "client_")
	if s := d.session(str(data, "session_id")); s != nil {
		s.Revision++
		if name == "session_view_changed" {
			data["revision"] = s.Revision
		}
	}
	packet := encoded(M{"type": "event", "payload": wireEvent(name, data), "seq": d.seq})
	var snap []byte
	for _, p := range d.peers {
		if p.gui && !transient {
			if snap == nil {
				snap = encoded(d.snapshot())
			}
			p.send(snap)
		}
		if p.wants(name, data) {
			p.send(packet)
		}
	}
	if !transient {
		select {
		case d.changed <- struct{}{}:
		default:
		}
	}
	for r := range d.scripts {
		r.publish(name, data)
	}
	if d.config != nil {
		d.config.publish(name, data)
	}
}
func (d *Server) output(b *Block, data []byte) {
	b.stream(data)
	var packet []byte
	for _, p := range d.peers {
		if p.watch[b.ID] != nil {
			if packet == nil {
				packet = encoded(M{"type": "output", "block_id": b.ID, "data": data})
			}
			p.send(packet)
		}
	}
}
func (d *Server) control(w http.ResponseWriter, r *http.Request) {
	up := websocket.Upgrader{Subprotocols: []string{"rex.control.v1"}, HandshakeTimeout: 5 * time.Second}
	c, e := up.Upgrade(w, r, nil)
	if e != nil {
		return
	}
	defer c.Close()
	if source := remote(r); source != nil {
		defer context.AfterFunc(source.ctx, func() { c.Close() })()
	}
	c.SetReadLimit(16 << 20)
	var hello M
	c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if c.ReadJSON(&hello) != nil || str(hello, "type") != "hello" {
		return
	}
	c.SetReadDeadline(time.Time{})
	p := &Peer{joined: time.Now().UTC(), remote: remote(r), ID: id("client"), Info: obj(hello, "client"), out: make(chan []byte, 512), conn: c, done: make(chan struct{}), watch: map[string]*Block{}}
	d.Lock()
	d.peers[p.ID] = p
	p.send(encoded(M{"type": "welcome", "client": M{"client_id": p.ID, "id": p.ID}, "protocol": "rex.control.v1", "api_server_revision": 41, "limits": M{"max_message_bytes": 16777216}, "carriers": []string{"websocket"}, "api_revision": min(41, num(hello, "api_revision", 41)), "api_min_revision": 0, "client_id": p.ID, "host_id": d.HostID, "server": M{"name": "saurus", "version": version, "platform": runtime.GOOS}, "seq": d.seq}))
	d.event("client_joined", M{"client": p.summary()})
	d.Unlock()
	defer func() {
		d.Lock()
		delete(d.peers, p.ID)
		if d.opts.exitEmpty && len(d.peers) == 0 {
			select {
			case d.changed <- struct{}{}:
			default:
			}
		}
		d.releasePeer(p)
		for sid := range p.attached {
			if d.session(sid) != nil {
				d.event("client_disconnected", M{"session_id": sid, "client_id": p.ID, "principal": p.summary()["principal"]})
			}
		}
		d.event("client_left", M{"client_id": p.ID})
		for k, t := range d.tickets {
			if t.owner == p {
				delete(d.tickets, k)
			}
		}
		for _, b := range p.watch {
			b.viewers.Add(-1)
		}
		close(p.done)
		d.Unlock()
	}()
	go func() {
		defer c.Close()
		for {
			select {
			case buf := <-p.out:
				c.SetWriteDeadline(time.Now().Add(15 * time.Second))
				if c.WriteMessage(websocket.TextMessage, buf) != nil {
					return
				}
			case <-p.done:
				return
			}
		}
	}()
	for {
		var msg M
		if c.ReadJSON(&msg) != nil {
			return
		}
		method := str(msg, "method")
		args := obj(msg, "payload")
		respond := func() {
			result, err := d.call(p, method, args)
			resp := M{"type": "response", "id": msg["id"], "payload": result}
			if err != nil {
				resp["error"] = M{"code": "request_failed", "message": err.Error()}
			}
			d.Lock()
			resp["seq"] = d.seq
			p.send(encoded(resp))
			d.Unlock()
		}
		if method == "client.action" || method == "lua.run" || method == "saurus.wait" {
			go respond()
		} else {
			respond()
		}
	}
}
func newServer() *Server {
	d := &Server{opts: defaultOptions(), instance: id("instance"), started: time.Now().UTC(), State: State{HostID: uuid.NewString(), Sessions: []*Session{}, Hosts: []M{}}, blocks: map[string]*Block{}, peers: map[string]*Peer{}, changed: make(chan struct{}, 1), stop: make(chan struct{}), prompts: map[string]chan M{}}
	d.config = newRuntime(d)
	return d
}
func serve(opts serverOptions) error {
	dir := stateDir()
	if e := os.MkdirAll(dir, 0700); e != nil {
		return e
	}
	if st, e := os.Lstat(dir); e != nil || !st.IsDir() || st.Mode().Perm()&0077 != 0 {
		return fmt.Errorf("server directory must be private: %s", dir)
	}
	lock, e := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return e
	}
	defer lock.Close()
	if e = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
		return fmt.Errorf("server already running")
	}
	sock := socketPath()
	if st, e := os.Lstat(sock); e == nil {
		if st.Mode()&os.ModeSocket == 0 {
			return fmt.Errorf("refusing to replace non-socket path")
		}
		if c, e := net.Dial("unix", sock); e == nil {
			c.Close()
			return fmt.Errorf("socket in use")
		}
		if e = os.Remove(sock); e != nil {
			return e
		}
	}
	mask := syscall.Umask(0077)
	ln, e := net.Listen("unix", sock)
	syscall.Umask(mask)
	if e != nil {
		return e
	}
	defer ln.Close()
	d := newServer()
	d.opts = opts
	if err := d.pair.load(); err != nil {
		return err
	}
	if err := d.reload(); err != nil {
		log.Print(err)
	}
	d.Lock()
	e = d.load()
	d.Unlock()
	if e != nil {
		return e
	}
	mux := d.mux()
	defer d.tail.shutdown(false)
	srv := http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	errors := make(chan error, 1)
	go func() { errors <- srv.Serve(ln) }()
	sig := make(chan os.Signal, 2)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer signal.Stop(sig)
	defer func() {
		srv.Close()
		d.Lock()
		d.stopping = true
		for _, b := range d.blocks {
			b.kill()
		}
		d.Unlock()
		if err := d.save(); err != nil {
			log.Print(err)
		}
	}()
	var tick <-chan time.Time
	for {
		select {
		case <-d.changed:
			if tick == nil {
				tick = time.After(120 * time.Millisecond)
			}
		case <-tick:
			tick = nil
			if opts.exitEmpty {
				d.Lock()
				empty := len(d.peers) == 0 && len(d.Sessions) == 0
				d.Unlock()
				if empty {
					return nil
				}
			}
			if e := d.save(); e != nil {
				log.Print(e)
			}
		case s := <-sig:
			if s == syscall.SIGHUP {
				d.reload()
			} else {
				return nil
			}
		case <-d.stop:
			return nil
		case err := <-errors:
			return err
		}
	}
}
func dial(auto bool) (*websocket.Conn, error) {
	path := socketPath()
	connect := func() (net.Conn, error) { return net.DialTimeout("unix", path, time.Second) }
	conn, err := connect()
	if err != nil && auto {
		exe, _ := os.Executable()
		if e := os.MkdirAll(stateDir(), 0700); e != nil {
			return nil, e
		}
		logFile, e := os.OpenFile(filepath.Join(stateDir(), "server.log"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600)
		if e != nil {
			return nil, e
		}
		defer logFile.Close()
		cmd := exec.Command(exe, "server", "run")
		cmd.Dir = home()
		cmd.Stdout = logFile
		cmd.Stderr = logFile
		cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
		if e = cmd.Start(); e != nil {
			return nil, e
		}
		cmd.Process.Release()
		for range 100 {
			time.Sleep(30 * time.Millisecond)
			conn, err = connect()
			if err == nil {
				break
			}
		}
	}
	if err != nil {
		return nil, fmt.Errorf("%w (check %s/server.log)", err, stateDir())
	}
	dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, HandshakeTimeout: 10 * time.Second, NetDialContext: func(context.Context, string, string) (net.Conn, error) { return conn, nil }}
	return handshake(dialer, "ws://localhost/api/control", conn)
}
func hostTarget(s string) (string, error) {
	if strings.HasPrefix(s, "https://") {
		return validateEndpoint(s)
	}
	return sshTarget(s)
}
func dialTLS(endpoint string) (*websocket.Conn, error) {
	u, e := validateEndpoint(endpoint)
	if e != nil {
		return nil, e
	}
	return handshake(websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, HandshakeTimeout: 12 * time.Second}, "wss://"+strings.TrimPrefix(u, "https://")+"/api/control", nil)
}
func handshake(dialer websocket.Dialer, address string, conn net.Conn) (*websocket.Conn, error) {
	c, _, e := dialer.Dial(address, nil)
	if e != nil {
		if conn != nil {
			conn.Close()
		}
		return nil, e
	}
	e = c.WriteJSON(M{"type": "hello", "api_revision": 41, "api_min_revision": 0, "client": M{"kind": "cli", "name": "saurus", "version": version, "platform": runtime.GOOS}})
	var welcome M
	if e == nil {
		e = c.ReadJSON(&welcome)
	}
	if e != nil || str(welcome, "type") != "welcome" {
		c.Close()
		return nil, fmt.Errorf("handshake failed: %v", e)
	}
	return c, nil
}

// A stdio bridge lets a native app use the identical transport locally and over SSH.
func bridge(c *websocket.Conn) error {
	done := make(chan error, 2)
	go func() {
		dec := json.NewDecoder(os.Stdin)
		for {
			var msg json.RawMessage
			if e := dec.Decode(&msg); e != nil {
				done <- e
				return
			}
			if e := c.WriteMessage(websocket.TextMessage, msg); e != nil {
				done <- e
				return
			}
		}
	}()
	go func() {
		for {
			_, buf, e := c.ReadMessage()
			if e != nil {
				done <- e
				return
			}
			if _, e = os.Stdout.Write(append(buf, '\n')); e != nil {
				done <- e
				return
			}
		}
	}()
	if err := <-done; err != io.EOF {
		return err
	}
	return nil
}
func rpc(c *websocket.Conn, method string, args M) (M, error) {
	if err := c.WriteJSON(M{"type": "request", "id": "1", "method": method, "payload": args}); err != nil {
		return nil, err
	}
	for {
		var msg M
		if err := c.ReadJSON(&msg); err != nil {
			return nil, err
		}
		if str(msg, "type") == "log" {
			fmt.Println(str(msg, "message"))
		}
		if str(msg, "type") != "response" {
			continue
		}
		if v := str(obj(msg, "error"), "message"); v != "" {
			return nil, fmt.Errorf("%s", v)
		}
		return obj(msg, "payload"), nil
	}
}
func sshTarget(s string) (string, error) {
	s = strings.TrimPrefix(s, "ssh://")
	if s == "" || strings.HasPrefix(s, "-") || strings.ContainsAny(s, " \t\r\n/") {
		return "", fmt.Errorf("expected [user@]host or an SSH config alias")
	}
	return s, nil
}

func wireEvent(name string, data M) M {
	sid := str(data, "session_id")
	event := M{"type": name, "payload": data}
	if name == "session_created" {
		return M{"type": name, "payload": M{"session": data}}
	}
	if sid == "" || name == "session_destroyed" {
		return event
	}
	if prefix, key, ok := strings.Cut(name, "."); ok {
		event = M{"type": "block_event", "payload": M{"block_id": data["block_id"], "creator_name": "com.superlogical." + prefix, "name": key, "payload": data}}
	}
	return M{"type": "session_event", "payload": M{"session_id": sid, "event": event}}
}
