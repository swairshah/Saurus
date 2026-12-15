package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"time"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/tsaddr"
)

// The GUI, CLI and data helpers are separate processes. They can ask the
// user's private daemon to open a stream to one of its known peers. The
// daemon never terminates the destination's TLS or SSH session.
const routePath = "/api/saurus/tailnet"
const routeProtocol = "saurus.tailnet.v1"

type tailRoute struct {
	life   context.Context
	stop   context.CancelFunc
	status func(context.Context) (*ipnstate.Status, error)
	dial   func(context.Context, string, string) (net.Conn, error)
}

func (t *tailService) configureRoutes(allow, outbound bool) {
	// Caller holds t.mu. Disabling an option also cancels its existing streams.
	if t.allow != allow {
		if t.endMembers != nil {
			t.endMembers()
			t.endMembers = nil
			t.members = nil
		}
		t.allow = allow
		if allow {
			t.members, t.endMembers = context.WithCancel(context.Background())
		}
	}
	if t.route != nil && !outbound {
		t.route.stop()
		t.route = nil
	}
	if t.route == nil && outbound {
		life, stop := context.WithCancel(context.Background())
		t.route = &tailRoute{life, stop, t.client.Status, t.node.Dial}
	}
}

// Accept only assigned peer addresses, full peer DNS names or an unambiguous
// first DNS label. Never use a subnet route, an exit node or host DNS here.
func peerAddress(st *ipnstate.Status, host string) (netip.Addr, bool) {
	if st == nil || st.BackendState != "Running" {
		return netip.Addr{}, false
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	ip, _ := netip.ParseAddr(host)
	var found netip.Addr
	for _, peer := range st.Peer {
		if peer == nil {
			continue
		}
		dns := strings.ToLower(strings.TrimSuffix(peer.DNSName, "."))
		short, _, _ := strings.Cut(dns, ".")
		for _, addr := range peer.TailscaleIPs {
			if !tsaddr.IsTailscaleIP(addr) {
				continue
			}
			if ip.IsValid() {
				if addr == ip {
					return addr, true
				}
				continue
			}
			if host != "" && (host == dns || host == short) {
				if found.IsValid() && found != addr {
					return netip.Addr{}, false
				}
				found = addr
				break
			}
		}
	}
	return found, found.IsValid()
}

func eligibleHost(host string) bool {
	if ip, err := netip.ParseAddr(host); err == nil {
		return tsaddr.IsTailscaleIP(ip)
	}
	h := strings.ToLower(strings.TrimSuffix(host, "."))
	if h == "localhost" || h == "" || len(h) > 253 || strings.Contains(h, ".") && !strings.HasSuffix(h, ".ts.net") {
		return false
	}
	for _, part := range strings.Split(h, ".") {
		if !hostPattern.MatchString(part) {
			return false
		}
	}
	return true
}
func (d *Server) handleTailRoute(w http.ResponseWriter, r *http.Request) {
	if r.Context().Value(localConnectionKey{}) == nil || remote(r) != nil || r.Header.Get("Origin") != "" {
		http.Error(w, "local session required", http.StatusForbidden)
		return
	}
	if r.ContentLength != 0 || (r.Method != http.MethodHead && (r.Method != http.MethodGet || r.Header.Get("Upgrade") != routeProtocol)) {
		http.Error(w, "invalid request", http.StatusBadRequest)
		return
	}
	host, rawPort, e := net.SplitHostPort(r.Header.Get("Saurus-Target"))
	port, pe := strconv.ParseUint(rawPort, 10, 16)
	if e != nil || pe != nil || port == 0 || !eligibleHost(host) {
		http.Error(w, "invalid target", 400)
		return
	}
	d.tail.mu.Lock()
	route := d.tail.route
	d.tail.mu.Unlock()
	if route == nil {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	defer context.AfterFunc(route.life, cancel)()
	st, e := route.status(ctx)
	if e != nil || route.life.Err() != nil {
		http.Error(w, "tailnet unavailable", 503)
		return
	}
	ip, found := peerAddress(st, host)
	if !found {
		if hostPattern.MatchString(host) {
			w.WriteHeader(http.StatusNoContent)
		} else {
			http.Error(w, "not a known peer", 502)
		}
		return
	}
	if r.Method == http.MethodHead {
		w.WriteHeader(200)
		return
	}
	target, err := route.dial(ctx, "tcp", netip.AddrPortFrom(ip, uint16(port)).String())
	if err != nil {
		http.Error(w, "peer unavailable", 502)
		return
	}
	defer target.Close()
	client, buffer, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return
	}
	defer client.Close()
	defer context.AfterFunc(route.life, func() { client.Close(); target.Close() })()
	if _, err = fmt.Fprintf(buffer, "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: %s\r\n\r\n", routeProtocol); err != nil || buffer.Flush() != nil {
		return
	}
	// Preserve early bytes, including the server identification sent by SSH.
	go func() {
		_, e := io.Copy(target, buffer.Reader)
		if half, ok := target.(interface{ CloseWrite() error }); ok && e == nil {
			half.CloseWrite()
		} else {
			target.Close()
		}
	}()
	io.Copy(client, target)
}

type bufferedPeer struct {
	net.Conn
	r *bufio.Reader
}

func (b *bufferedPeer) Read(data []byte) (int, error) { return b.r.Read(data) }

// A miss (including the absence of an embedded server) uses the normal
// system transport. A failed connection to a known peer is never retried
// over a different network.
func viaTailnet(ctx context.Context, address string, probe bool) (net.Conn, bool, error) {
	host, _, e := net.SplitHostPort(address)
	if e != nil || !eligibleHost(host) {
		return nil, false, nil
	}
	dial := net.Dialer{Timeout: 500 * time.Millisecond}
	c, e := dial.DialContext(ctx, "unix", socketPath())
	if e != nil {
		return nil, false, nil
	}
	keep := false
	defer func() {
		if !keep {
			c.Close()
		}
	}()
	deadline := time.Now().Add(10 * time.Second)
	if end, ok := ctx.Deadline(); ok && end.Before(deadline) {
		deadline = end
	}
	c.SetDeadline(deadline)
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	method := http.MethodGet
	if probe {
		method = http.MethodHead
	}
	req, _ := http.NewRequestWithContext(ctx, method, "http://localhost"+routePath, nil)
	req.Header.Set("Saurus-Target", address)
	if !probe {
		req.Header.Set("Connection", "Upgrade")
		req.Header.Set("Upgrade", routeProtocol)
	}
	if e = req.Write(c); e != nil {
		return nil, false, e
	}
	reader := bufio.NewReader(c)
	res, e := http.ReadResponse(reader, req)
	if e != nil {
		return nil, false, e
	}
	switch res.StatusCode {
	case http.StatusNotFound, http.StatusNoContent:
		return nil, false, nil
	case http.StatusOK:
		if probe {
			return nil, true, nil
		}
	case http.StatusSwitchingProtocols:
		if !probe && res.Header.Get("Upgrade") == routeProtocol {
			if !stop() {
				return nil, false, ctx.Err()
			}
			c.SetDeadline(time.Time{})
			keep = true
			return &bufferedPeer{c, reader}, true, nil
		}
	}
	return nil, false, fmt.Errorf("embedded Tailscale could not connect to %s (%s)", address, res.Status)
}

func dialHost(ctx context.Context, network, address string) (net.Conn, error) {
	c, used, e := viaTailnet(ctx, address, false)
	if e != nil || used {
		return c, e
	}
	return (&net.Dialer{}).DialContext(ctx, network, address)
}

func tailSSHCommand(host, port string) error {
	c, used, e := viaTailnet(context.Background(), net.JoinHostPort(host, port), false)
	if e != nil {
		return e
	}
	if !used {
		return errors.New("no embedded Tailscale route to SSH host")
	}
	defer c.Close()
	go func() {
		io.Copy(c, os.Stdin)
		if b, ok := c.(*bufferedPeer); ok {
			if u, ok := b.Conn.(*net.UnixConn); ok {
				u.CloseWrite()
			}
		}
	}()
	_, e = io.Copy(os.Stdout, c)
	return e
}

func tailSSHOptions(host, port string) ([]string, error) {
	_, ok, e := viaTailnet(context.Background(), net.JoinHostPort(host, first(port, "22")), true)
	if e != nil || !ok {
		return nil, e
	}
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	// Use fixed shell text. Paths and verified host names are passed as data.
	if err = os.Setenv("SAURUS_TAIL_HELPER", exe); err != nil {
		return nil, err
	}
	if err = os.Setenv("SAURUS_TAIL_HOST", host); err != nil {
		return nil, err
	}
	return []string{"-o", `ProxyCommand="$SAURUS_TAIL_HELPER" tail-ssh "$SAURUS_TAIL_HOST" %p`}, nil
}
