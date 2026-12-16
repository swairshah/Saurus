package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

var errForwardTransport = errors.New("forward connection interrupted")

// Local listeners and tunnel IDs survive control reconnects. Individual
// streams and their pending data requests live only for one connection.
type forwardGroup struct {
	host, sid      string
	reconnectToken string
	blocks         map[string]forwardRequest
	listeners      map[string]net.Listener
	attempt        atomic.Pointer[forwardAttempt]
	queued         []forwardRequest
	owners         map[string]bool
	signIn         chan struct{}
}

// The server may report restored listeners as active before welcome has
// reached us. A local accept waits for that specific attempt to be ready.
// If it fails, the socket cannot leak into a subsequent connection.
type forwardAttempt struct {
	incoming chan forwardRequest
	done     chan struct{}
}

func (g *forwardGroup) beginAttempt() {
	g.attempt.Store(&forwardAttempt{incoming: make(chan forwardRequest), done: make(chan struct{})})
}

func (g *forwardGroup) endAttempt() {
	close(g.attempt.Swap(nil).done)
	g.queued = nil
}

// A reverse listener can receive its first request between the welcome
// and any of the ownership replies. Keep only the bounded connection refs.
// The pump checks each ID against the final set of owned listeners.
func (g *forwardGroup) rpc(c *websocket.Conn, method string, args M) (M, error) {
	return rpcWithEvents(c, method, args, func(m M) {
		outer := obj(obj(m, "payload"), "payload")
		p := obj(obj(outer, "event"), "payload")
		if len(g.queued) >= 128 || str(outer, "session_id") != g.sid || str(p, "name") != "connection_requested" {
			return
		}
		key, ref := str(p, "block_id"), str(obj(p, "payload"), "ref")
		if key != "" && ref != "" && len(key) <= 256 && len(ref) <= 256 {
			g.queued = append(g.queued, forwardRequest{block: key, ref: ref})
		}
	})
}

func (g *forwardGroup) remove(id string) {
	if l := g.listeners[id]; l != nil {
		l.Close()
		delete(g.listeners, id)
	}
	delete(g.blocks, id)
}

func (g *forwardGroup) accept(ctx context.Context, key string, l net.Listener) {
	for {
		conn, err := l.Accept()
		if err != nil {
			return
		}
		attempt := g.attempt.Load()
		if attempt == nil {
			conn.Close()
			continue
		}
		if g.signIn != nil {
			conn = &signInConn{Conn: conn, traffic: g.signIn}
		}
		select {
		case attempt.incoming <- forwardRequest{block: key, ref: id("conn"), conn: conn}:
		case <-attempt.done:
			conn.Close()
		case <-ctx.Done():
			conn.Close()
			return
		}
	}
}

func (g *forwardGroup) run(ctx context.Context, c *websocket.Conn) error {
	for {
		err := g.pump(ctx, c)
		g.endAttempt()
		if err == nil || ctx.Err() != nil {
			gracefulClose(c)
		} else {
			c.Close()
		}
		if ctx.Err() != nil {
			return nil
		}
		if !errors.Is(err, errForwardTransport) {
			return err
		}
		c, err = g.reconnect(ctx)
		if err != nil || c == nil {
			return err
		}
	}
}

// Never autostart a replacement daemon or look up a similarly named session
// on retry. Only the exact original session and block IDs are candidates.
func (g *forwardGroup) reconnect(ctx context.Context) (*websocket.Conn, error) {
	for delay := 100 * time.Millisecond; ; delay = min(delay*2, 3*time.Second) {
		select {
		case <-ctx.Done():
			return nil, nil
		case <-time.After(delay):
		}
		if ctx.Err() != nil {
			return nil, nil
		}
		g.beginAttempt()
		c, err := g.restoreConnection(ctx)
		if c != nil {
			return c, nil
		}
		g.endAttempt()
		if err == nil || ctx.Err() != nil {
			return nil, nil
		}
		if !errors.Is(err, errForwardTransport) {
			return nil, err
		}
	}
}

// The server can restore listeners before the welcome reaches the helper.
// If interrupted in that interval, allow one bounded ownership check so
// we can close just our surviving blocks instead of orphaning them.
func (g *forwardGroup) restoreConnection(parent context.Context) (*websocket.Conn, error) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(parent), 10*time.Second)
	defer cancel()
	defer context.AfterFunc(parent, func() {
		select {
		case <-ctx.Done():
		case <-time.After(1500 * time.Millisecond):
			cancel()
		}
	})()
	c, err := g.dial(ctx)
	if err != nil {
		return nil, errForwardTransport
	}
	stop := context.AfterFunc(ctx, func() { c.Close() })
	err = g.reclaim(c)
	if !stop() || err != nil {
		c.Close()
		if err == nil {
			err = errForwardTransport
		}
		return nil, err
	}
	if parent.Err() != nil || len(g.blocks) == 0 {
		closeForwardBlocks(c, g.sid, g.blocks, nil)
		gracefulClose(c)
		return nil, nil
	}
	return c, nil
}

func (g *forwardGroup) dial(ctx context.Context) (*websocket.Conn, error) {
	dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, NetDialContext: endpointDialer(g.host)}
	url := "ws://localhost/api/control"
	if networkEndpoint(g.host) {
		endpoint, err := validateHostURL(g.host)
		if err != nil {
			return nil, err
		}
		url = websocketURL(endpoint, "control")
	} else {
		dialer.NetDialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socketPath())
		}
	}
	meta := M{"reconnect_token": g.reconnectToken}
	c, err := handshakeContext(ctx, dialer, url, nil, &meta)
	if err == nil {
		// A successful hello consumes the prior token, even if the following
		// session or tunnel refresh is interrupted.
		g.reconnectToken = str(obj(meta, "client"), "reconnect_token")
	}
	return c, err
}

func (g *forwardGroup) reclaim(c *websocket.Conn) error {
	sessions, err := g.rpc(c, "session.list", M{})
	if err != nil {
		return errForwardTransport
	}
	if findRow(sessions, "sessions", "session_id", g.sid) == nil {
		return exitStatus(3)
	}
	a := M{"session_id": g.sid}
	attached, err := g.rpc(c, "session.attach", a)
	if err != nil {
		return errForwardTransport
	}
	owner := str(attached, "client_id")
	if owner == "" || str(obj(attached, "view"), "session_id") != g.sid {
		return fmt.Errorf("inconsistent forward session attachment")
	}
	if _, err := g.labelForwardClient(c); err != nil {
		return errForwardTransport
	}
	blocks, err := g.rpc(c, "session.list_blocks", a)
	if err != nil {
		return errForwardTransport
	}
	var keys []string
	for key := range g.blocks {
		b := findRow(blocks, "blocks", "block_id", key)
		if str(b, "creator_name") != tunnel {
			g.remove(key)
			continue
		}
		if id := str(b, "owner"); id != "" {
			if id == owner && g.owners[id] {
				// The server already restored this listener during hello.
				continue
			}
			if !g.owners[id] {
				g.remove(key)
				continue
			}
			// The server has not observed the previous socket close yet.
			return errForwardTransport
		}
		info, err := g.rpc(c, tunnel+".info", M{"session_id": g.sid, "block_id": key})
		if err != nil {
			return errForwardTransport
		}
		if !g.owners[str(info, "last_owner")] {
			g.remove(key)
			continue
		}
		keys = append(keys, key)
	}
	if len(keys) == 0 {
		return nil
	}
	// If the reply is lost, the next attempt can identify this owner too.
	g.owners[owner] = true
	reply, err := g.rpc(c, "session.own_block", M{"session_id": g.sid, "block_ids": keys, "mode": "request"})
	if err != nil {
		return errForwardTransport
	}
	for _, key := range keys {
		if str(findRow(reply, "blocks", "block_id", key), "owner") != owner {
			g.remove(key)
		}
	}
	g.owners = map[string]bool{owner: true}
	return nil
}
