package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/url"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const controlProtocol = "rex.control.v1"

// Keep user-specified ports exact. Return explicit ports even for 443 so
// another connection (e.g. a transfer) cannot select a different server.
func controlEndpoints(address string) ([]string, error) {
	canonical, err := validateEndpoint(address)
	if err != nil {
		return nil, err
	}
	u, _ := url.Parse(canonical)
	if u.Port() != "" {
		return []string{canonical}, nil
	}
	return []string{canonical + ":443", canonical + ":7297"}, nil
}

func websocketURL(endpoint, channel string) string {
	return "wss://" + strings.TrimPrefix(endpoint, "https://") + "/api/" + channel
}

// DialContext does not interrupt a blocked upgrade read on an already
// connected socket. Cancel that read too, until ownership is transferred.
func upgradeControl(ctx context.Context, endpoint string, dialer websocket.Dialer) (*websocket.Conn, error) {
	dialer.Subprotocols = []string{controlProtocol}
	dial := dialer.NetDialContext
	if dial == nil {
		dial = dialHost
	}
	var stop func() bool
	dialer.NetDialContext = func(connectCtx context.Context, network, addr string) (net.Conn, error) {
		conn, err := dial(connectCtx, network, addr)
		if err == nil {
			stop = context.AfterFunc(ctx, func() { conn.Close() })
		}
		return conn, err
	}
	c, _, err := dialer.DialContext(ctx, websocketURL(endpoint, "control"), nil)
	if stop != nil {
		stop()
	}
	if err != nil {
		return nil, err
	}
	if c.Subprotocol() != controlProtocol {
		c.Close()
		return nil, fmt.Errorf("server did not select %s", controlProtocol)
	}
	return c, nil
}

func firstControl(ctx context.Context, endpoints []string, dialer websocket.Dialer) (*websocket.Conn, string, error) {
	if len(endpoints) == 1 {
		conn, err := upgradeControl(ctx, endpoints[0], dialer)
		return conn, endpoints[0], err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	type attempt struct {
		index int
		conn  *websocket.Conn
		err   error
	}
	results := make(chan attempt)
	for i, endpoint := range endpoints {
		go func() {
			conn, err := upgradeControl(ctx, endpoint, dialer)
			select {
			case results <- attempt{i, conn, err}:
			case <-ctx.Done():
				if conn != nil {
					conn.Close()
				}
			}
		}()
	}
	failed := make([]error, len(endpoints))
	for range endpoints {
		select {
		case <-ctx.Done():
			return nil, "", ctx.Err()
		case r := <-results:
			endpoint := endpoints[r.index]
			if r.err == nil {
				return r.conn, endpoint, nil
			}
			failed[r.index] = fmt.Errorf("%s: %w", endpoint, r.err)
		}
	}
	return nil, "", errors.Join(failed...)
}

// Race the verified WebSocket upgrades only. Exactly one connection gets
// the client identity, recovery token, and any subsequent commands.
func dialControl(parent context.Context, address string, dialer websocket.Dialer, hello *M) (*websocket.Conn, string, error) {
	endpoints, err := controlEndpoints(address)
	if err != nil {
		return nil, "", err
	}
	ctx, cancel := context.WithTimeout(parent, 12*time.Second)
	defer cancel()
	conn, endpoint, err := firstControl(ctx, endpoints, dialer)
	if err != nil {
		return nil, "", err
	}
	conn, err = welcomeClient(ctx, conn, hello)
	return conn, endpoint, err
}
