package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
	"tailscale.com/net/tsaddr"
)

const controlProtocol = "rex.control.v1"

func networkEndpoint(address string) bool {
	return strings.HasPrefix(address, "https://") || strings.HasPrefix(address, "http://")
}

// HTTP is opt-in for a tailnet peer. Pairing and the coordination
// service continue to use the stricter HTTPS-only validator.
func validateHostURL(address string) (string, error) {
	if !strings.HasPrefix(address, "http://") {
		return validateEndpoint(address)
	}
	secure, err := validateEndpoint("https://" + strings.TrimPrefix(address, "http://"))
	if err != nil {
		return "", err
	}
	u, err := url.Parse(secure)
	if err != nil {
		return "", err
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	if !eligibleHost(host) || !(strings.HasSuffix(host, ".ts.net") || tailnetIP(host)) {
		return "", fmt.Errorf("HTTP requires a Tailscale IP address or a .ts.net hostname")
	}
	u.Scheme = "http"
	return u.String(), nil
}

func tailnetIP(host string) bool {
	ip, err := netip.ParseAddr(host)
	return err == nil && ip.Zone() == "" && tsaddr.IsTailscaleIP(ip)
}

// For a system Tailscale installation check each resolved address before
// connect. Do not resolve once to check and again when opening the socket.
func checkTailnetAddress(address string) error {
	host, _, err := net.SplitHostPort(address)
	if err != nil || !tailnetIP(host) {
		return fmt.Errorf("refusing HTTP outside the Tailscale address range")
	}
	return nil
}

func dialTailnetHTTP(ctx context.Context, network, address string) (net.Conn, error) {
	c, used, err := viaTailnet(ctx, address, false)
	if err != nil || used {
		return c, err
	}
	d := net.Dialer{ControlContext: func(_ context.Context, _, addr string, _ syscall.RawConn) error {
		return checkTailnetAddress(addr)
	}}
	return d.DialContext(ctx, network, address)
}

func endpointDialer(endpoint string) func(context.Context, string, string) (net.Conn, error) {
	if strings.HasPrefix(endpoint, "http://") {
		return dialTailnetHTTP
	}
	return dialHost
}

// Keep user-specified ports exact. Return explicit ports even for 443 so
// another connection (e.g. a transfer) cannot select a different server.
func controlEndpoints(address string) ([]string, error) {
	canonical, err := validateHostURL(address)
	if err != nil {
		return nil, err
	}
	u, err := url.Parse(canonical)
	if err != nil {
		return nil, err
	}
	if u.Port() != "" || u.Scheme == "http" {
		return []string{canonical}, nil
	}
	return []string{canonical + ":443", canonical + ":7297"}, nil
}

func websocketURL(endpoint, channel string) string {
	return "ws" + strings.TrimPrefix(endpoint, "http") + "/api/" + channel
}

func upgradeControl(ctx context.Context, endpoint string, dialer websocket.Dialer) (*websocket.Conn, error) {
	dialer.Subprotocols = []string{controlProtocol}
	if dialer.NetDialContext == nil {
		dialer.NetDialContext = endpointDialer(endpoint)
	}
	c, err := upgradeSocket(ctx, websocketURL(endpoint, "control"), dialer)
	if err != nil {
		return nil, err
	}
	if c.Subprotocol() != controlProtocol {
		c.Close()
		return nil, fmt.Errorf("server did not select %s", controlProtocol)
	}
	return c, nil
}

// DialContext does not interrupt a blocked upgrade read on an already
// connected socket. Cancel that read too, until ownership is transferred.
func upgradeSocket(ctx context.Context, address string, dialer websocket.Dialer) (*websocket.Conn, error) {
	dial := dialer.NetDialContext
	var stop func() bool
	dialer.NetDialContext = func(connectCtx context.Context, network, addr string) (net.Conn, error) {
		conn, err := dial(connectCtx, network, addr)
		if err == nil {
			stop = context.AfterFunc(ctx, func() { conn.Close() })
		}
		return conn, err
	}
	c, _, err := dialer.DialContext(ctx, address, nil)
	if stop != nil {
		stop()
	}
	return c, err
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
