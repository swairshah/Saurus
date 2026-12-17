package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

type forwardSpec struct {
	reverse bool
	spec    string
}
type forwardRequest struct {
	block, ref, network, address string
	conn                         net.Conn
}

// Recognize [address:]port:host:port and absolute or ~/ Unix socket paths
// in place of either endpoint. Require brackets for IPv6 literals.
func parseForward(spec string, reverse bool) (M, M, error) {
	// Colons inside a bracketed IPv6 literal aren't field separators.
	var parts []string
	for len(spec) > 0 {
		start := 0
		if spec[0] == '[' {
			end := strings.IndexByte(spec, ']')
			if end < 0 || end+1 >= len(spec) || spec[end+1] != ':' {
				return nil, nil, fmt.Errorf("invalid bracketed address")
			}
			start = end + 1
		}
		i := strings.IndexByte(spec[start:], ':')
		if i < 0 {
			parts = append(parts, spec)
			break
		}
		i += start
		if i == 0 || i+1 == len(spec) {
			return nil, nil, fmt.Errorf("invalid port mapping")
		}
		parts = append(parts, spec[:i])
		spec = spec[i+1:]
	}
	parse := func(s string, listen bool) (M, error) {
		if strings.Contains(s, "/") {
			if listen != reverse {
				path, err := filepath.Abs(expand(s))
				if err != nil {
					return nil, err
				}
				s = path
			}
			return M{"path": s}, nil
		}
		k := "host"
		if listen {
			k = "address"
		}
		addr, port := "127.0.0.1", s
		if strings.Contains(s, ":") {
			var err error
			addr, port, err = net.SplitHostPort(s)
			if err != nil {
				return nil, err
			}
		}
		n, e := strconv.ParseUint(port, 10, 16)
		if e != nil {
			return nil, fmt.Errorf("invalid port")
		}
		return M{k: addr, "port": float64(n)}, nil
	}
	n := len(parts)
	if n < 2 || n > 4 {
		return nil, nil, fmt.Errorf("expected [bind_address:]port:host:port or socket paths")
	}
	split := n - 2
	if strings.Contains(parts[n-1], "/") {
		split = n - 1
	}
	if split < 1 || split > 2 {
		return nil, nil, fmt.Errorf("invalid forwarding endpoints")
	}
	l, e := parse(strings.Join(parts[:split], ":"), true)
	if e != nil {
		return nil, nil, e
	}
	r, e := parse(strings.Join(parts[split:], ":"), false)
	if e != nil {
		return nil, nil, e
	}
	for i, a := range []M{l, r} {
		if _, _, e := forwardEndpoint(a, i == 0); e != nil {
			return nil, nil, e
		}
	}
	return l, r, nil
}
func (r forwardRequest) connect(ctx context.Context, host, ticket string) error {
	c := r.conn
	if c == nil {
		d := net.Dialer{Timeout: 8 * time.Second}
		var e error
		c, e = d.DialContext(ctx, r.network, r.address)
		if e != nil {
			return e
		}
	}
	defer c.Close()
	s, e := openStream(host, ticket)
	if e != nil {
		return e
	}
	defer s.close()
	defer context.AfterFunc(ctx, func() { s.conn.Close(); c.Close() })()
	if s.receiver != nil {
		s.receiver.ctx = ctx
	}
	s.duplex = true
	relay(c, s)
	return nil
}

// A Rex server retains an unowned tunnel after the control socket disappears.
// Explicitly close just the blocks created by this command, including on
// partial setup failure. Once streaming starts only the event loop may read.
func closeForwardBlocks(c *websocket.Conn, sid string, blocks map[string]forwardRequest, msgs <-chan M) {
	if len(blocks) == 0 {
		return
	}
	deadline := time.Now().Add(1500 * time.Millisecond)
	c.SetWriteDeadline(deadline)
	if msgs == nil {
		c.SetReadDeadline(deadline)
	}
	pending := make(map[string]bool)
	for key := range blocks {
		args := M{"session_id": sid, "block_id": key}
		if msgs == nil {
			_, _ = rpc(c, "block.close", args)
			continue
		}
		token := id("close")
		if c.WriteJSON(M{"type": "request", "method": "block.close", "id": token, "payload": args}) != nil {
			return
		}
		pending[token] = true
	}
	timer := time.NewTimer(time.Until(deadline))
	defer timer.Stop()
	for len(pending) > 0 {
		select {
		case m, ok := <-msgs:
			if !ok {
				return
			}
			if str(m, "type") == "response" {
				delete(pending, str(m, "id"))
			}
		case <-timer.C:
			return
		}
	}
}

func forwardCLI(parent context.Context, c *websocket.Conn, host, sid string, specs []forwardSpec, agent string, watchStdin bool, shortcut *forwardTarget, reconnectToken string) error {
	if len(specs) == 0 && agent == "" {
		return fmt.Errorf("specify -L or -R and a port mapping")
	}
	ctx, stop := signal.NotifyContext(parent, os.Interrupt, syscall.SIGTERM)
	defer stop()
	attach, e := rpc(c, "session.attach", M{"session_id": sid})
	if e != nil {
		return e
	}
	sid = str(obj(attach, "view"), "session_id")
	owner := str(attach, "client_id")
	if sid == "" || owner == "" {
		return fmt.Errorf("missing session or client ID for forward")
	}
	g := &forwardGroup{
		reconnectToken: reconnectToken,
		host:           host, sid: sid, blocks: map[string]forwardRequest{}, listeners: map[string]net.Listener{},
		owners: map[string]bool{owner: true},
	}
	label, e := g.labelForwardClient(c)
	if e != nil {
		return e
	}
	if agent != "" {
		dial, err := agentDialPath(agent, sid)
		if err != nil {
			return err
		}
		key, err := g.agentBlock(c, sid, owner, agent)
		if err != nil {
			return err
		}
		g.blocks[key] = forwardRequest{block: key, network: "unix", address: dial}
		if watchStdin {
			// The SSH channel closes its stdin when the invoking client goes away.
			go func() {
				var buf [1]byte
				_, _ = os.Stdin.Read(buf[:])
				stop()
			}()
		}
		g.beginAttempt()
		return g.run(ctx, c)
	}
	available, e := idleForwards(c, sid, label)
	if e != nil {
		return e
	}
	ready := false
	created := map[string]forwardRequest{}
	var reuse []string
	var ipv6 net.Listener
	if shortcut != nil && shortcut.signIn {
		// Never take ownership of somebody else's retained tunnel.
		available = nil
		g.signIn = make(chan struct{}, 1)
		if strings.HasPrefix(shortcut.address, "localhost:") {
			// A browser may resolve localhost to either family. Reserve
			// both before announcing readiness, or fail without browsing.
			_, port, _ := net.SplitHostPort(shortcut.bind)
			ipv6, e = net.Listen("tcp6", net.JoinHostPort("::1", port))
			if e != nil {
				return e
			}
			defer ipv6.Close()
		}
	}
	defer func() {
		for _, l := range g.listeners {
			l.Close()
		}
		if !ready {
			closeForwardBlocks(c, sid, created, nil)
		}
	}()
	for _, spec := range specs {
		left, right, e := parseForward(spec.spec, spec.reverse)
		if e != nil {
			return e
		}
		flavor, kind, opts := tunnel+".dial", "-L", right
		netType, addr, _ := forwardEndpoint(left, true)
		dstNet, dst, _ := forwardEndpoint(right, false)
		var l net.Listener
		if spec.reverse {
			kind, flavor, opts = "-R", tunnel+".listen", left
			opts["client_target"] = dst
		} else {
			l, e = listenForward(netType, addr)
			if e != nil {
				return e
			}
			opts["client_address"] = l.Addr().String()
		}
		// Match the requested listener before port 0 was assigned. An
		// explicit new dynamic request always gets its own block.
		mapping := forwardMatch(spec.reverse, addr, dst, str(opts, "path"))
		k, found := available[mapping]
		if found {
			delete(available, mapping)
			reuse = append(reuse, k)
		} else {
			res, err := g.rpc(c, "session.new_block", M{"session_id": sid, "label": "fwd " + kind + " " + spec.spec, "flavor": flavor, "options": opts})
			if err != nil {
				if l != nil {
					l.Close()
				}
				return err
			}
			k = str(res, "block_id")
		}
		g.blocks[k] = forwardRequest{block: k, network: dstNet, address: dst}
		if !found {
			created[k] = g.blocks[k]
		}
		if l != nil {
			g.listeners[k] = l
		}
	}
	// Only claim previous blocks after the entire group is ready.
	if len(reuse) != 0 {
		reply, err := g.rpc(c, "session.own_block", M{"session_id": sid, "block_ids": reuse, "mode": "request"})
		if err != nil {
			return err
		}
		for _, key := range reuse {
			if str(findRow(reply, "blocks", "block_id", key), "owner") != owner {
				return fmt.Errorf("forward %s is already in use", key)
			}
		}
	}
	if shortcut != nil {
		// open and share each manage one listener. Port 0 is only known
		// after creation. Ask the listening side for its assigned address.
		for key := range g.blocks {
			var address string
			if l := g.listeners[key]; l != nil {
				address = l.Addr().String()
			} else {
				info, err := g.rpc(c, tunnel+".info", M{"session_id": sid, "block_id": key})
				if err != nil {
					return err
				}
				address = str(info, "address")
				if u, err := url.Parse(host); err == nil && u.Scheme == "https" {
					shortcut.serverName = u.Hostname()
				}
			}
			link, err := shortcut.published(address)
			if err != nil {
				return err
			}
			if _, err = fmt.Println(link); err != nil {
				return err
			}
			if shortcut.open {
				go func() {
					if err := launchForwardURL(ctx, link); err != nil && ctx.Err() == nil {
						fmt.Fprintln(os.Stderr, "Could not open the URL automatically.", err)
					}
				}()
			}
		}
	}
	ready = true
	if g.signIn != nil {
		go watchSignIn(ctx, stop, g.signIn, 10*time.Minute, 5*time.Second)
		// The app keeps a pipe open for the lifetime of the request.
		go func() { _, _ = io.Copy(io.Discard, os.Stdin); stop() }()
	}
	g.beginAttempt()
	for key, l := range g.listeners {
		go g.accept(ctx, key, l)
		if ipv6 != nil {
			go g.accept(ctx, key, ipv6)
		}
	}
	return g.run(ctx, c)
}

func (g *forwardGroup) pump(parent context.Context, c *websocket.Conn) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	blocks, sid := g.blocks, g.sid
	msgs := make(chan M)
	readerDone := make(chan struct{})
	defer close(readerDone)
	go func() {
		defer close(msgs)
		for {
			var m M
			if c.ReadJSON(&m) != nil {
				return
			}
			select {
			case msgs <- m:
			case <-readerDone:
				return
			}
		}
	}()
	pending := map[string]forwardRequest{}
	defer func() {
		for _, r := range pending {
			if r.conn != nil {
				r.conn.Close()
			}
		}
	}()
	request := func(r forwardRequest) error {
		if len(pending) >= 128 {
			if r.conn != nil {
				r.conn.Close()
			}
			return nil
		}
		key := id("stream")
		pending[key] = r
		return c.WriteJSON(M{"id": key, "type": "request", "method": "data.connect", "payload": M{"session_id": sid, "block_id": r.block, "data_ref_id": r.ref, "subprotocol": byteProtocol}})
	}
	for _, q := range g.queued {
		if r, ok := blocks[q.block]; ok && g.listeners[q.block] == nil {
			r.ref = q.ref
			if err := request(r); err != nil {
				return errForwardTransport
			}
		}
	}
	g.queued = nil
	incoming := g.attempt.Load().incoming
	for len(blocks) > 0 {
		select {
		case <-ctx.Done():
			closeForwardBlocks(c, sid, blocks, msgs)
			return nil
		case r := <-incoming:
			if _, ok := blocks[r.block]; !ok {
				r.conn.Close()
				continue
			}
			if e := request(r); e != nil {
				r.conn.Close()
				return errForwardTransport
			}
		case m, ok := <-msgs:
			if !ok {
				return errForwardTransport
			}
			if str(m, "type") == "response" {
				key := str(m, "id")
				r, ok := pending[key]
				if !ok {
					continue
				}
				delete(pending, key)
				if v := str(obj(m, "error"), "message"); v != "" {
					if r.conn != nil {
						r.conn.Close()
					}
					fmt.Fprintln(os.Stderr, v)
					continue
				}
				go func() {
					if e := r.connect(ctx, g.host, str(obj(m, "payload"), "ticket")); e != nil && ctx.Err() == nil {
						fmt.Fprintln(os.Stderr, e)
					}
				}()
				continue
			}
			outer := obj(m, "payload")
			if str(outer, "type") == "session_destroyed" && str(obj(outer, "payload"), "session_id") == sid {
				return exitStatus(3)
			}
			ev := obj(obj(outer, "payload"), "event")
			p := obj(ev, "payload")
			k := str(p, "block_id")
			r, ok := blocks[k]
			if !ok {
				continue
			}
			if str(ev, "type") == "block_closed" || (str(ev, "type") == "block_owner_changed" && !g.owners[str(p, "owner")]) {
				g.remove(k)
			} else if str(p, "name") == "connection_requested" && g.listeners[k] == nil {
				r.ref = str(obj(p, "payload"), "ref")
				if e := request(r); e != nil {
					return errForwardTransport
				}
			}
		}
	}
	return nil
}
