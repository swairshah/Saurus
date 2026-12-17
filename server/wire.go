package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const version = "0.4.0"

func socketPath() string {
	return first(os.Getenv("SAURUS_SOCKET"), filepath.Join(stateDir(), "server.sock"))
}

type Peer struct {
	pointer        mouseSelection
	reconnectKey   [32]byte
	origin         string
	revision       int
	serial         uint64
	question       *prompt
	routes         map[string]chan routeResult
	performing     []*performance
	offered        []M
	validators     map[string]*actionValidator
	uploads        map[string]*uploadBatch
	remote         *transportPeer
	local          M
	script         *Runtime
	ID             string `json:"client_id"`
	Label          string `json:"label"`
	Info           M      `json:"client"`
	conn           *websocket.Conn
	out            chan []byte
	done           chan struct{}
	watch          map[string]*Block
	background     backgroundPanes
	subscription   *desktopSubscription
	notifyPaused   bool
	noticeSession  string
	reportedOutput map[string]bool
	offerPreviews  bool
	nextPreview    time.Time
	responders     map[string]*Block
	gui            bool
	terminalFrames bool
	notices        bool
	selectExpiry   bool
	actionReplies  bool
	restoreSession string
	restoreFrom    string
	disableControl bool
	joined         time.Time
	attached       map[string]bool
	// A desktop observes the whole tree. Its presence does not grant
	// explicit stream attachments or duplicate the public event feed.
	memberships map[string]sessionPresence
	joinedAs    M
	scope       string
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
	return d.desktopState(d.Active)
}

// A reconnect must not move other clients to the returning Mac's session.
// Keep that selection across metadata updates until focus changes.
func (d *Server) desktopSession(p *Peer) string {
	if p != nil && p.restoreSession != "" {
		if p.restoreFrom == d.Active {
			if s := d.session(p.restoreSession); s != nil && s.ID == p.restoreSession {
				return s.ID
			}
		}
		p.restoreSession = ""
	}
	return d.Active
}

func (d *Server) desktopState(active string) M {
	state := d.State
	state.Active = active
	state.Hosts = d.book.desktop
	config := M{"block_actions": localPaletteActions}
	maps.Copy(config, d.config.meta)
	return M{
		"type": "state", "extended_status": true, "selection_ranges": true, "live_programs": true, "action_replies": true,
		"terminal_notifications": true, "sizes_on_watch": true, "terminal_replies": supportsTerminalReplies,
		"state": state, "config": config, "config_error": d.configError, "seq": d.seq,
	}
}
func closedEvent(sid string, b *Block, reason string) M {
	return M{"session_id": sid, "block_id": b.ID, "reason": reason, "creator_name": b.Creator, "label": b.Label, "flavor": b.Flavor}
}
func (d *Server) event(name string, data M) {
	d.publish(name, data, false)
}

// Layout edits run under the server lock. Keep every public event and
// revision, but send native windows only the final layout and terminal grids.
func (d *Server) batchDesktopChanges() func() {
	if d.batchDesktop {
		return func() {}
	}
	d.batchDesktop = true
	return func() {
		d.batchDesktop = false
		d.sendDesktopStates()
	}
}

func (d *Server) sendDesktopStates() {
	var frame *desktopFrame
	snapshots := map[string][]byte{}
	for _, p := range d.peers {
		if !p.gui {
			continue
		}
		active := d.desktopSession(p)
		if p.subscription != nil {
			if frame == nil {
				frame = newDesktopFrame(d.desktopState(active))
			}
			p.send(encoded(p.subscription.next(frame, active)))
			continue
		}
		if snapshots[active] == nil {
			snapshots[active] = encoded(d.desktopState(active))
		}
		p.send(snapshots[active])
	}
}

func (d *Server) publish(name string, data M, intermediate bool) {
	if d.wake != nil {
		close(d.wake)
		d.wake = nil
	}
	if d.opts.exitEmpty {
		d.updateIdleDeadline(time.Now())
	}
	d.seq++
	// A single layout edit can publish several events. Only the view change
	// advances its revision. Client presence and terminal traffic use seq.
	if name == "session_view_changed" {
		if s := d.session(str(data, "session_id")); s != nil {
			s.Revision++
			data["revision"] = s.Revision
		}
	}
	d.pluginEvent(name, data)
	// Bells and clipboard reports travel with the terminal bytes and have
	// public events, but don't change any persisted session or sidebar field.
	transient := intermediate || strings.HasPrefix(name, "client_") || name == "terminal.desktop_notification" ||
		name == "terminal.bell" || name == "terminal.clipboard_written" ||
		name == "terminal.progress_report" || name == "terminal.ports_changed" ||
		name == "terminal.selection_copied" || name == "terminal.url_clicked"
	if !intermediate && name == "block_owner_changed" {
		// A placed owner change is followed by one complete view per session.
		b := d.blocks[str(data, "block_id")]
		transient = b != nil && b.Placement == "placed"
	}
	frame := wireEvent(name, data)
	packet := encoded(M{"type": "event", "payload": frame, "seq": d.seq})
	if !transient && !d.batchDesktop {
		d.sendDesktopStates()
	}
	for _, p := range d.peers {
		// A GUI watch includes only visible panes. Notify the desktop of
		// background activity without watching, resizing or replaying a PTY.
		if name == "terminal.desktop_notification" && p.gui && p.notices {
			// Reserve the control queue for replies if a program floods OSC 9.
			if len(p.out)*2 < cap(p.out) {
				p.send(packet)
			}
			continue
		}
		// The local Lua extension block_label_changed has no public frame.
		if name != "block_label_changed" && p.wants(name, data) {
			p.send(packet)
		}
	}
	if !transient && name != "terminal.process_changed" {
		select {
		case d.changed <- struct{}{}:
		default:
		}
	}
	// A standalone script can wait for an event without registering a
	// handler. Only the loaded configuration has fixed subscriptions.
	toConfig := d.config.subscribed(name, data)
	if !toConfig && len(d.scripts) == 0 {
		return
	}
	// Local Lua handlers use the same fields as public session subscribers.
	if str(frame, "type") == "session_event" && !strings.Contains(name, ".") {
		payload := obj(obj(obj(frame, "payload"), "event"), "payload")
		data = maps.Clone(payload)
		data["session_id"] = obj(frame, "payload")["session_id"]
	}
	for r := range d.scripts {
		r.publish(name, data)
	}
	if toConfig {
		d.config.publish(name, data)
	}
}
func (d *Server) output(b *Block, data []byte) {
	if len(data) == 0 {
		return
	}
	var text, binary []byte
	for _, p := range d.peers {
		if p.watch[b.ID] == nil {
			p.noteUnwatchedOutput(b)
			continue
		}
		if p.deferOutput(b.ID, data) {
			continue
		}
		packet := &text
		if p.terminalFrames {
			packet = &binary
		}
		if *packet == nil {
			*packet = terminalPacket(p.terminalFrames, desktopOutput, b.ID, data)
		}
		p.send(*packet)
	}
}

// The ordered portion ends when the request completes or suspends for a
// user prompt. Replies and read-only calls can always use this connection.
func orderedRPC(method string, args M) bool {
	switch method {
	case "saurus.selection", "saurus.watch":
		// Resolve a completed drag before the next watch drops its pane.
		// Both operate on the peer's current view, in socket read order.
		return false
	case "block.method":
		// The desktop writes ordinary text through block.method while
		// shortcuts arrive as client.key or block.event on the same socket.
		// A direct write must not overtake a key still running its callback.
		return str(args, "method") == "write" || str(args, "method") == "input"
	case terminal + ".write", terminal + ".input":
		return true
	case "client.action", "client.key", "block.event", "client.undo_close", "block.close", "session.destroy", "saurus.close_empty_session",
		"session.new_block", "session.new_window", "session.close_window", "session.move_window",
		"session.transfer_window", "session.move_block", "session.detach_block", "session.focus_next_window",
		"session.focus_previous_window", "session.focus_window", "session.focus_block", "session.focus_next_pane",
		"session.focus_previous_pane", "session.focus_direction", "session.new_split", "session.new_layer",
		"session.zoom_block", "session.resize_pane", "session.swap_blocks", "session.float_block",
		"session.resize_layer", "session.set_layer_state", "session.raise_layer", "session.lower_layer", "session.close_layer":
		return true
	}
	return false
}
func (d *Server) control(w http.ResponseWriter, r *http.Request) {
	up := websocket.Upgrader{CheckOrigin: d.checkOrigin, Subprotocols: []string{controlProtocol}, HandshakeTimeout: 5 * time.Second}
	c, e := up.Upgrade(w, r, nil)
	if e != nil {
		return
	}
	defer c.Close()
	if source := remote(r); source != nil {
		defer context.AfterFunc(source.ctx, func() { c.Close() })()
	}
	c.SetReadLimit(maxMessageBytes)
	var hello M
	c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if c.ReadJSON(&hello) != nil || str(hello, "type") != "hello" {
		return
	}
	c.SetReadDeadline(time.Time{})
	p := &Peer{revision: int(num(hello, "api_revision", 0)), joined: time.Now().UTC(), remote: remote(r), ID: id("client"), out: make(chan []byte, 512), conn: c, done: make(chan struct{}), watch: map[string]*Block{}}
	p.readClientInfo(obj(hello, "client"))
	p.origin = r.Header.Get("Origin")
	p.offerActions(asMaps(hello, "actions"))
	d.Lock()
	p.local, _ = r.Context().Value(localConnectionKey{}).(M)
	old := d.resume(p, str(hello, "reconnect_token"), time.Now())
	client := M{"client_id": p.ID, "id": p.ID, "reconnect_token": p.issueReconnectToken()}
	if old != nil {
		client["resumed"] = true
	}
	d.peers[p.ID] = p
	p.send(encoded(M{
		"type": "welcome", "client": client, "protocol": controlProtocol, "api_server_revision": apiRevision,
		"limits": M{"max_message_bytes": maxMessageBytes}, "carriers": []string{"websocket"},
		"api_revision": min(apiRevision, num(hello, "api_revision", apiRevision)), "api_min_revision": 0,
		"client_id": p.ID, "host_id": d.HostID, "seq": d.seq,
		"server": M{
			"name": "saurus", "version": version, "platform": runtime.GOOS,
			"extended_status": true, "action_replies": true, "terminal_frames": true,
		},
	}))
	if old != nil {
		d.restorePeer(p, old)
	} else {
		d.event("client_joined", M{"client": p.summary()})
	}
	abrupt := true
	d.Unlock()
	defer func() {
		d.Lock()
		d.disconnect(p, abrupt, time.Now().UTC())
		if d.opts.exitEmpty && len(d.peers) == 0 {
			d.updateIdleDeadline(time.Now())
			select {
			case d.changed <- struct{}{}:
			default:
			}
		}
		for k, t := range d.tickets {
			if t.owner == p {
				delete(d.tickets, k)
			}
		}
		for _, b := range p.responders {
			b.responders.Add(-1)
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
				if c.WriteMessage(desktopFrameType(buf), buf) != nil {
					return
				}
			case <-p.done:
				return
			}
		}
	}()
	ordered := make(chan func(), 512)
	go func() {
		for {
			select {
			case <-p.done:
				return
			case work := <-ordered:
				select {
				case <-p.done:
					return
				default:
					work()
				}
			}
		}
	}()
	var previous string
	for {
		var msg M
		if err := c.ReadJSON(&msg); err != nil {
			abrupt = !websocket.IsCloseError(err, websocket.CloseNormalClosure, websocket.CloseGoingAway)
			return
		}
		method := str(msg, "method")
		args, valid := msg["payload"].(M)
		if msg["payload"] == nil {
			args, valid = M{}, true
		}
		var pending *performance
		if valid && method == "client.perform" {
			pending = d.beginPerform(p, args)
		}
		after := previous
		respond := func(release func()) {
			var result any
			var err error
			if release != nil {
				defer release()
			}
			// One failed request must not end the process and every
			// terminal it holds. The handlers release the server lock
			// with defer, so it is free again by the time this runs.
			defer func() {
				if v := recover(); v != nil {
					reportPanic("request "+method, v)
					p.send(encoded(M{"type": "response", "id": msg["id"], "error": M{"code": "internal", "status": 500, "message": "the server failed to handle this request"}}))
				}
			}()
			if !valid {
				err = badRequest("expected an object for the request payload")
			} else if pending != nil {
				result, err = pending.wait()
			} else if method == "client.action" {
				result, err = d.actionWithYield(p, method, args, release)
			} else {
				result, err = d.call(p, method, args)
			}
			if after != "" && method == "client.action" && err == nil {
				if m, ok := result.(M); ok {
					m["ordered_after"] = after
				}
			}
			resp := M{"type": "response", "id": msg["id"], "payload": result}
			if err != nil {
				resp["error"] = M{"code": "request_failed", "message": err.Error()}
				if method == "client.action" {
					resp["error"] = M{"code": "internal", "status": 500, "message": err.Error()}
				}
				if failure, ok := asRequestError(err); ok {
					resp["error"] = M{"code": failure.code, "status": failure.status, "message": failure.message}
				}
			}
			func() {
				d.Lock()
				defer d.Unlock()
				resp["seq"] = d.seq
				p.send(encoded(resp))
			}()
		}
		if orderedRPC(method, args) {
			work := func() {
				if method != "client.action" {
					respond(nil)
					return
				}
				ready := make(chan struct{})
				go respond(sync.OnceFunc(func() { close(ready) }))
				select {
				case <-ready:
				case <-p.done:
				}
			}
			select {
			case ordered <- work:
				previous = str(msg, "id")
			default:
				p.send(encoded(M{"type": "response", "id": msg["id"], "error": M{"code": "busy", "status": 429, "message": "ordered request queue is full"}}))
			}
		} else if pending != nil || method == "lua.run" || method == "saurus.wait" {
			go respond(nil)
		} else {
			respond(nil)
		}
	}
}
func newServer() *Server {
	d := &Server{opts: defaultOptions(), instance: uuid.NewString(), started: time.Now().UTC(), State: State{HostID: uuid.NewString(), Sessions: []*Session{}, Hosts: []M{}}, blocks: map[string]*Block{}, peers: map[string]*Peer{}, changed: make(chan struct{}, 1), stop: make(chan struct{})}
	d.config = newRuntime(d)
	return d
}

// Called with the server lock. Repeated state notifications while empty
// must not extend the grace period. Any new control client cancels it.
func (d *Server) updateIdleDeadline(now time.Time) {
	if len(d.peers) != 0 || len(d.Sessions) != 0 {
		d.idleDeadline = time.Time{}
	} else if d.idleDeadline.IsZero() {
		d.idleDeadline = now.Add(10 * time.Second)
	}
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
	serverLog, logError := configureLogging(dir, opts)
	if logError != nil {
		return logError
	}
	if serverLog != nil {
		defer func() { serverLog.file.Close() }()
	}
	sock := socketPath()
	ln, e := controlListener(sock)
	if e != nil {
		return e
	}
	defer ln.Close()
	d := newServer()
	defer d.agents.cleanup()
	defer d.removeRexdTempLink()
	d.opts = opts
	if err := d.web.load(opts.origins); err != nil {
		return fmt.Errorf("web client origins: %w", err)
	}
	if err := d.pair.load(); err != nil {
		return err
	}
	defer d.tail.shutdown(false)
	if opts.tail.start {
		params, err := opts.tail.parameters()
		if err != nil {
			return err
		}
		if _, err = d.tailCommand(&Peer{}, "server.tailscale.enable", params); err != nil {
			return err
		}
	}
	if err := d.reload(); err != nil {
		slog.Error("configuration failed", "error", err)
	}
	d.Lock()
	e = d.load()
	if e == nil {
		e = d.persistentHostID()
	}
	if e == nil {
		d.loadHosts()
	}
	d.Unlock()
	if e != nil {
		return e
	}
	if err := d.syncPlugins("", false); err != nil {
		return err
	}
	defer d.stopPlugins()
	pluginDone := make(chan struct{})
	defer close(pluginDone)
	go d.monitorPlugins(pluginDone)
	portContext, cancelPorts := context.WithCancel(context.Background())
	defer cancelPorts()
	go d.monitorPorts(portContext)
	slog.Info("server started", "pid", os.Getpid(), "socket", sock)
	defer slog.Info("server stopped", "pid", os.Getpid())
	mux := d.mux()
	mux.HandleFunc(routePath, d.handleTailRoute)
	srv := http.Server{Handler: localOnly(mux), ConnContext: localConnection, ReadHeaderTimeout: 5 * time.Second}
	errors := make(chan error, 1)
	d.automation.restore()
	go func() { errors <- srv.Serve(ln) }()
	sig := make(chan os.Signal, 2)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer signal.Stop(sig)
	defer func() {
		srv.Close()
		d.Lock()
		d.stopping = true
		d.scanPrograms(false)
		for _, b := range d.blocks {
			b.kill()
		}
		audio, _ := d.deviceBackend.(interface{ shutdown() })
		d.Unlock()
		if audio != nil {
			audio.shutdown()
		}
		if err := d.save(); err != nil {
			slog.Error("could not save server state", "error", err)
		}
	}()
	defer d.automation.close()
	foreground := time.NewTicker(250 * time.Millisecond)
	defer foreground.Stop()
	refresh := time.NewTicker(1500 * time.Millisecond)
	defer refresh.Stop()
	var tick, idle <-chan time.Time
	var scheduled time.Time
	for {
		if opts.exitEmpty {
			d.Lock()
			d.updateIdleDeadline(time.Now())
			deadline := d.idleDeadline
			d.Unlock()
			if deadline != scheduled {
				scheduled, idle = deadline, nil
				if !deadline.IsZero() {
					idle = time.After(time.Until(deadline))
				}
			}
		}
		select {
		case <-idle:
			d.Lock()
			stillEmpty := d.idleDeadline == scheduled && len(d.peers) == 0 && len(d.Sessions) == 0
			d.Unlock()
			if stillEmpty {
				return nil
			}
			scheduled, idle = time.Time{}, nil
		case now := <-foreground.C:
			d.scanForeground(now)
		case <-refresh.C:
			d.automation.refresh()
			d.Lock()
			d.scanPrograms(false)
			d.Unlock()
		case <-d.changed:
			if tick == nil {
				tick = time.After(120 * time.Millisecond)
			}
		case <-tick:
			tick = nil
			if e := d.save(); e != nil {
				slog.Error("could not save server state", "error", e)
			}
		case s := <-sig:
			if s == syscall.SIGHUP {
				if serverLog != nil {
					if err := serverLog.reopen(dir); err != nil {
						slog.Error("could not reopen log", "error", err)
					} else {
						slog.Info("server log reopened")
					}
				} else if err := d.reload(); err != nil {
					slog.Error("configuration failed", "error", err)
				}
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
func dial(auto bool, metadata ...*M) (*websocket.Conn, error) {
	return dialWithStart(auto, nil, metadata...)
}
func dialWithStart(auto bool, launch *startRequest, metadata ...*M) (*websocket.Conn, error) {
	path := socketPath()
	connect := func() (net.Conn, error) { return net.DialTimeout("unix", path, time.Second) }
	conn, err := connect()
	// An inaccessible socket can belong to a running server. Starting
	// another daemon can hide the original sandbox or permissions error.
	if err != nil && !errors.Is(err, os.ErrNotExist) && !errors.Is(err, syscall.ECONNREFUSED) {
		return nil, fmt.Errorf("cannot connect to Saurus Server: %w", err)
	}
	if err == nil && launch != nil && len(launch.env) > 0 {
		fmt.Fprintln(os.Stderr, "Server is already running. Environment unchanged:", strings.Join(slices.Sorted(maps.Keys(launch.env)), ", "))
	}
	if err != nil && auto {
		if e := startDetached(launch); e != nil {
			return nil, e
		}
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
	dialer := websocket.Dialer{Subprotocols: []string{controlProtocol}, HandshakeTimeout: 10 * time.Second, NetDialContext: func(context.Context, string, string) (net.Conn, error) { return conn, nil }}
	return handshake(dialer, "ws://localhost/api/control", conn, metadata...)
}

// Keep bare paths literal in host records, even when they contain URL escapes.
func socketEndpoint(s string) bool {
	return strings.HasPrefix(s, "/") || strings.HasPrefix(s, "unix:///")
}

// A socket reported by Rex may be a file URL with escaped spaces. Give
// an existing literal path priority so a '%' in a file name stays valid.
func socketURLPath(endpoint string) string {
	if strings.HasPrefix(endpoint, "/") {
		return endpoint
	}
	raw := strings.TrimPrefix(endpoint, "unix://")
	if strings.Contains(raw, "%") {
		if _, err := os.Lstat(raw); os.IsNotExist(err) {
			if path, e := url.PathUnescape(raw); e == nil && !strings.ContainsAny(path, "\x00\r\n") {
				return path
			}
		}
	}
	return raw
}

func hostTarget(s string) (string, error) {
	s = normalizeHostEndpoint(s)
	if socketEndpoint(s) {
		if strings.IndexFunc(s, unicode.IsControl) >= 0 {
			return "", fmt.Errorf("invalid socket path")
		}
		return s, nil
	}
	if networkEndpoint(s) {
		return validateHostURL(s)
	}
	_, e := parseSSH(s)
	return strings.TrimPrefix(s, "ssh://"), e
}
func handshake(dialer websocket.Dialer, address string, conn net.Conn, metadata ...*M) (*websocket.Conn, error) {
	return handshakeContext(context.Background(), dialer, address, conn, metadata...)
}

func handshakeContext(ctx context.Context, dialer websocket.Dialer, address string, conn net.Conn, metadata ...*M) (*websocket.Conn, error) {
	c, _, e := dialer.DialContext(ctx, address, nil)
	if e != nil {
		if conn != nil {
			conn.Close()
		}
		return nil, e
	}
	return welcomeClient(ctx, c, metadata...)
}

func welcomeClient(ctx context.Context, c *websocket.Conn, metadata ...*M) (*websocket.Conn, error) {
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	platform := runtime.GOOS
	if platform == "darwin" {
		platform = "macos"
	}
	kind, name := "cli", "saurus"
	if len(metadata) > 0 && metadata[0] != nil && str(*metadata[0], "kind") == "app" {
		kind, name = "app", "Saurus"
		// An SSH bridge can run on Linux on behalf of the Mac desktop.
		if str(*metadata[0], "platform") == "macos" {
			platform = "macos"
		}
	}
	hello := M{"type": "hello", "api_revision": apiRevision, "api_min_revision": 0, "client": M{"kind": kind, "name": name, "version": version, "platform": platform}}
	if len(metadata) > 0 && metadata[0] != nil {
		if token := str(*metadata[0], "reconnect_token"); token != "" {
			hello["reconnect_token"] = token
		}
	}
	e := c.WriteJSON(hello)
	var welcome M
	if e == nil {
		e = c.ReadJSON(&welcome)
	}
	if e != nil || str(welcome, "type") != "welcome" {
		c.Close()
		return nil, fmt.Errorf("handshake failed: %v", e)
	}
	if len(metadata) > 0 && metadata[0] != nil {
		*metadata[0] = welcome
	}
	return c, nil
}

func gracefulClose(c *websocket.Conn) {
	_ = c.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(500*time.Millisecond))
	c.Close()
}

// A stdio bridge lets a native app use the identical transport locally and over SSH.
func bridge(c *websocket.Conn, localDesktop bool, input io.Reader, desktopRecovery, terminalFrames bool) error {
	done := make(chan error, 2)
	go func() {
		dec := json.NewDecoder(input)
		for {
			var msg json.RawMessage
			if e := dec.Decode(&msg); e != nil {
				done <- e
				return
			}
			// An SSH failure also closes stdin. Only an explicit disconnect
			// from the desktop should relinquish the server's recovery window.
			if desktopRecovery && bytes.Equal(msg, []byte(`{"type":"saurus.disconnect"}`)) {
				// Let the caller close the connection after selecting this
				// result. Otherwise the reader can report our own socket close
				// as a transport failure before the writer reports success.
				done <- nil
				return
			}
			if terminalFrames {
				msg = withTerminalFrames(msg)
			}
			if e := c.WriteMessage(websocket.TextMessage, msg); e != nil {
				done <- e
				return
			}
		}
	}()
	go func() {
		for {
			kind, buf, e := c.ReadMessage()
			if e == nil && kind == websocket.BinaryMessage {
				buf, e = terminalJSON(buf)
			}
			if e != nil {
				done <- e
				return
			}
			if localDesktop {
				buf = legacyIconReply(buf)
			}
			if _, e = os.Stdout.Write(append(buf, '\n')); e != nil {
				done <- e
				return
			}
		}
	}()
	if err := <-done; err == nil {
		gracefulClose(c)
	} else if err != io.EOF {
		return err
	}
	return nil
}
func rpc(c *websocket.Conn, method string, args M) (M, error) {
	return rpcWithEvents(c, method, args, nil)
}

func rpcWithEvents(c *websocket.Conn, method string, args M, event func(M)) (M, error) {
	if err := c.WriteJSON(M{"type": "request", "id": "1", "method": method, "payload": args}); err != nil {
		return nil, err
	}
	for {
		var msg M
		if err := c.ReadJSON(&msg); err != nil {
			return nil, err
		}
		if str(msg, "type") == "log" {
			if flag(msg, "stderr", false) {
				fmt.Fprintln(os.Stderr, str(msg, "message"))
			} else {
				fmt.Println(str(msg, "message"))
			}
		}
		if str(msg, "type") != "response" {
			if event != nil && str(msg, "type") == "event" {
				event(msg)
			}
			continue
		}
		if v := str(obj(msg, "error"), "message"); v != "" {
			return nil, fmt.Errorf("%s", v)
		}
		return obj(msg, "payload"), nil
	}
}

func wireEvent(name string, data M) M {
	sid := str(data, "session_id")
	event := M{"type": name, "payload": data}
	if name == "session_created" {
		return M{"type": name, "payload": M{"session": data}}
	}
	if sid == "" {
		return event
	}
	switch name {
	case "session_destroyed":
		return M{"type": name, "payload": fields(data, "session_id")}
	case "session_moved":
		return event
	case "session_view_changed":
		event["payload"] = fields(data, "revision")
	case "session_label_changed":
		event["payload"] = fields(data, "label")
	case "window_created", "window_label_changed":
		event["payload"] = fields(data, "window_id label")
	case "window_closed", "active_window_changed":
		payload := M{}
		if id := str(data, "window_id"); id != "" {
			payload["window_id"] = id
		}
		event["payload"] = payload
	case "client_connected", "client_disconnected", "client_connection_changed":
		event["payload"] = fields(data, "client_id principal connected_at connection_state connection_lost_at")
	case "block_owner_changed":
		event["payload"] = fields(data, "block_id owner previous reason")
	case "block_created", "block_closed":
		event["payload"] = fields(data, "block_id creator_name flavor label reason")
	case "block_event":
		event["payload"] = fields(data, "block_id creator_name name payload")
	}
	if prefix, key, ok := strings.Cut(name, "."); ok {
		payload := creatorPayload(name, data)
		event = M{"type": "block_event", "payload": M{"block_id": data["block_id"], "creator_name": "com.superlogical." + prefix, "name": key, "payload": payload}}
	}
	return M{"type": "session_event", "payload": M{"session_id": sid, "event": event}}
}

func creatorPayload(name string, data M) M {
	var payload M
	switch name {
	case "terminal.program_status_changed", "terminal.program_status_removed":
		payload = fields(data, "id ids record reason")
	case "terminal.desktop_notification":
		payload = fields(data, "title body")
	case "terminal.program_resume_changed":
		payload = fields(data, "records reason")
	case "terminal.ports_changed":
		payload = fields(data, "status ports processes truncated")
	case "terminal.progress_report":
		payload = fields(data, "state progress")
	default:
		// Routing metadata belongs to the outer session and block envelopes.
		// Keep the original record intact for local subscribers and filters.
		payload = maps.Clone(data)
		delete(payload, "session_id")
		delete(payload, "block_id")
		delete(payload, "creator_name")
	}
	return payload
}
