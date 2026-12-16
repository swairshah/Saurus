package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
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
	incoming       chan forwardRequest
	online         atomic.Bool
	owners         map[string]bool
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
		if !g.online.Load() {
			conn.Close()
			continue
		}
		select {
		case g.incoming <- forwardRequest{block: key, ref: id("conn"), conn: conn}:
		case <-ctx.Done():
			conn.Close()
			return
		}
	}
}

func (g *forwardGroup) run(ctx context.Context, c *websocket.Conn) error {
	for {
		g.online.Store(true)
		err := g.pump(ctx, c)
		g.online.Store(false)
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
		c, err := g.dial(ctx)
		if err != nil {
			continue
		}
		stop := context.AfterFunc(ctx, func() { c.Close() })
		c.SetReadDeadline(time.Now().Add(10 * time.Second))
		c.SetWriteDeadline(time.Now().Add(10 * time.Second))
		err = g.reclaim(c)
		stop()
		if err == nil && len(g.blocks) != 0 && ctx.Err() == nil {
			c.SetReadDeadline(time.Time{})
			c.SetWriteDeadline(time.Time{})
			return c, nil
		}
		c.Close()
		if err == nil || ctx.Err() != nil {
			return nil, nil
		}
		if !errors.Is(err, errForwardTransport) {
			return nil, err
		}
	}
}

func (g *forwardGroup) dial(parent context.Context) (*websocket.Conn, error) {
	ctx, cancel := context.WithTimeout(parent, 10*time.Second)
	defer cancel()
	dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, NetDialContext: dialHost}
	url := "ws://localhost/api/control"
	if strings.HasPrefix(g.host, "https://") {
		endpoint, err := validateEndpoint(g.host)
		if err != nil {
			return nil, err
		}
		url = "wss://" + strings.TrimPrefix(endpoint, "https://") + "/api/control"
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
	sessions, err := rpc(c, "session.list", M{})
	if err != nil {
		return errForwardTransport
	}
	if findRow(sessions, "sessions", "session_id", g.sid) == nil {
		return exitStatus(3)
	}
	a := M{"session_id": g.sid}
	attached, err := rpc(c, "session.attach", a)
	if err != nil {
		return errForwardTransport
	}
	owner := str(attached, "client_id")
	if owner == "" || str(obj(attached, "view"), "session_id") != g.sid {
		return fmt.Errorf("inconsistent forward session attachment")
	}
	if _, err := labelForwardClient(c); err != nil {
		return errForwardTransport
	}
	blocks, err := rpc(c, "session.list_blocks", a)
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
		info, err := rpc(c, tunnel+".info", M{"session_id": g.sid, "block_id": key})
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
	reply, err := rpc(c, "session.own_block", M{"session_id": g.sid, "block_ids": keys, "mode": "request"})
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
