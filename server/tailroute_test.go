package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/types/key"
)

func routeFixture(t *testing.T, d *Server) {
	t.Helper()
	// Stay within Darwin's short sockaddr_un path limit.
	dir, e := os.MkdirTemp("/tmp", "sa-route-")
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { os.Remove(dir) })
	name := filepath.Join(dir, "server.sock")
	t.Setenv("SAURUS_SOCKET", name)
	ln, err := net.Listen("unix", name)
	if err != nil {
		t.Fatal(err)
	}
	mux := d.mux()
	mux.HandleFunc(routePath, d.handleTailRoute)
	srv := &http.Server{Handler: localOnly(mux), ConnContext: localConnection}
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close() })
}

func TestTailRouteIdentity(t *testing.T) {
	st := &ipnstate.Status{BackendState: "Running", Peer: map[key.NodePublic]*ipnstate.PeerStatus{}}
	st.Peer[key.NewNode().Public()] = &ipnstate.PeerStatus{DNSName: "build.test.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.88.0.5"), netip.MustParseAddr("fd7a:115c:a1e0::8")}}
	st.Peer[key.NewNode().Public()] = &ipnstate.PeerStatus{DNSName: "bad.test.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("127.0.0.1")}}
	for _, host := range []string{"build", "BUILD.test.ts.net", "build.test.ts.net.", "100.88.0.5", "fd7a:115c:a1e0::8"} {
		if _, ok := peerAddress(st, host); !ok || !eligibleHost(host) {
			t.Error(host)
		}
	}
	for _, host := range []string{"bad", "no-such-host", "other.test.ts.net", "100.88.0.8", "127.0.0.1", "example.com", "build.test.ts.net.example", ""} {
		if _, ok := peerAddress(st, host); ok {
			t.Error(host)
		}
	}
	for _, host := range []string{"localhost", "127.0.0.1", "::1", "a.b", "*.ts.net", "build.ts.net\r\nTest: value"} {
		if eligibleHost(host) {
			t.Error(host)
		}
	}
	st.Peer[key.NewNode().Public()] = &ipnstate.PeerStatus{DNSName: "build.other.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.88.0.6")}}
	if _, ok := peerAddress(st, "build"); ok {
		t.Error("allowed ambiguous name")
	}
}

func TestTailRouteTransport(t *testing.T) {
	f := setup(t)
	routeFixture(t, f.d)
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	const addr = "build.test.ts.net:2222"
	if _, ok, e := viaTailnet(ctx, addr, true); ok || e != nil {
		t.Fatal(ok, e)
	}
	rec := httptest.NewRecorder()
	f.d.handleTailRoute(rec, httptest.NewRequest("HEAD", routePath, nil))
	if rec.Code != 403 {
		t.Fatalf("non-local request got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	f.d.mux().ServeHTTP(rec, httptest.NewRequest("GET", routePath, nil))
	if rec.Code != 404 {
		t.Fatalf("route visible on external server")
	}
	st := &ipnstate.Status{BackendState: "Running", Peer: map[key.NodePublic]*ipnstate.PeerStatus{
		key.NewNode().Public(): {DNSName: "build.test.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.88.0.5")}},
	}}
	life, stop := context.WithCancel(ctx)
	defer stop()
	f.d.tail.mu.Lock()
	f.d.tail.status = M{"state": "running"}
	f.d.tail.route = &tailRoute{life, stop, func(context.Context) (*ipnstate.Status, error) { return st, nil }, func(_ context.Context, network, addr string) (net.Conn, error) {
		if network != "tcp" || addr != "100.88.0.5:2222" {
			t.Errorf("routed to %q %q", network, addr)
		}
		a, b := net.Pipe()
		go func() {
			defer b.Close()
			io.WriteString(b, "hello")
			io.Copy(b, b)
		}()
		return a, nil
	}}
	f.d.tail.mu.Unlock()
	if !flag(f.d.tail.snapshot(), "outbound", false) {
		t.Fatal("missing flag")
	}
	if _, ok, e := viaTailnet(ctx, "unrelated:22", true); ok || e != nil {
		t.Fatal("wrong host")
	}
	if _, ok, e := viaTailnet(ctx, "unknown.test.ts.net:22", false); ok || e == nil {
		t.Fatal("unknown device bypassed validation")
	}
	if _, ok, e := viaTailnet(ctx, addr, true); !ok || e != nil {
		t.Fatal(ok, e)
	}
	t.Setenv("SAURUS_TAIL_HOST", "")
	t.Setenv("SAURUS_TAIL_HELPER", "")
	opts, e := tailSSHOptions("build", "2222")
	if e != nil || len(opts) != 2 || !strings.HasPrefix(opts[1], "ProxyCommand=") || os.Getenv("SAURUS_TAIL_HOST") != "build" {
		t.Fatal(opts, e)
	}
	c, e := dialHost(ctx, "tcp", addr)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	data := make([]byte, 8)
	if _, e = io.WriteString(c, "abc"); e != nil {
		t.Fatal(e)
	}
	if _, e = io.ReadFull(c, data); e != nil || string(data) != "helloabc" {
		t.Fatal(e, string(data))
	}
	f.d.tail.mu.Lock()
	f.d.tail.configureRoutes(false, false)
	f.d.tail.mu.Unlock()
	if _, e = c.Read(data); e == nil || os.IsTimeout(e) {
		t.Fatal("route survived disabling", e)
	}
	if _, ok := f.d.tail.snapshot()["outbound"]; ok {
		t.Fatal("disabled flag advertised")
	}
}

func TestExplicitTailnetHTTP(t *testing.T) {
	for _, host := range []string{"build.test.ts.net", "100.72.9.4", "[fd7a:115c:a1e0::3]"} {
		raw := "http://" + host + ":7297"
		got, e := controlEndpoints(raw)
		if e != nil || len(got) != 1 || got[0] != raw {
			t.Fatal(raw, got, e)
		}
		if _, e = validateEndpoint(raw); e == nil {
			t.Fatal("accepted HTTP for coordination", raw)
		}
		if _, e = validatedHost(M{"label": "test", "endpoints": []any{raw}}); e != nil {
			t.Fatal("host rejected", raw, e)
		}
	}
	for _, host := range []string{"example.org", "test.ts.net.example.org", "build..ts.net", "user@build.ts.net", "100.63.9.4", "100.115.92.2", "100.128.1.1", "127.0.0.1", "[::1]"} {
		if _, e := hostTarget("http://" + host + ":7297"); e == nil {
			t.Errorf("unexpected HTTP endpoint %q", host)
		}
	}
	for _, target := range []string{"192.0.2.42:7297", "example.ts.net:7297", "[2001:db8::1]:7297", "127.0.0.1:80"} {
		if e := checkTailnetAddress(target); e == nil {
			t.Errorf("accepted non-tailnet destination %q", target)
		}
	}
	if err := checkTailnetAddress("[fd7a:115c:a1e0::45]:7297"); err != nil {
		t.Fatal(err)
	}
	if err := checkTailnetAddress("100.75.2.1:7297"); err != nil {
		t.Fatal(err)
	}
	if conn, err := dialTailnetHTTP(t.Context(), "tcp", "127.0.0.1:7297"); err == nil {
		conn.Close()
		t.Fatal("connected to a non-tailnet address")
	} else if !strings.Contains(err.Error(), "refusing HTTP") {
		t.Fatal(err)
	}
}

func TestTailnetHTTPChannels(t *testing.T) {
	f := setup(t)
	k := f.create()
	f.d.Lock()
	sid := f.d.blocks[k].Session
	supportsSnapshots := f.d.blocks[k].ghost.render(3) != nil
	f.d.Unlock()
	routeFixture(t, f.d)
	target := httptest.NewServer(f.d.mux())
	defer target.Close()
	ctx, stop := context.WithTimeout(t.Context(), 6*time.Second)
	defer stop()
	st := &ipnstate.Status{BackendState: "Running", Peer: map[key.NodePublic]*ipnstate.PeerStatus{
		key.NewNode().Public(): {DNSName: "build.test.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.88.0.5")}},
	}}
	f.d.tail.mu.Lock()
	f.d.tail.status = M{"state": "running"}
	f.d.tail.route = &tailRoute{ctx, stop, func(context.Context) (*ipnstate.Status, error) { return st, nil }, func(parent context.Context, network, addr string) (net.Conn, error) {
		if network != "tcp" || addr != "100.88.0.5:7297" {
			t.Errorf("wrong peer %s", addr)
		}
		return (&net.Dialer{}).DialContext(parent, network, target.Listener.Addr().String())
	}}
	f.d.tail.mu.Unlock()
	for _, host := range []string{"build.test.ts.net", "100.88.0.5"} {
		url := "http://" + host + ":7297"
		control, endpoint, err := dialControl(ctx, url, websocket.Dialer{}, nil)
		if err != nil {
			t.Fatal(err)
		}
		if endpoint != url {
			t.Fatal(endpoint)
		}
		control.SetReadDeadline(time.Now().Add(3 * time.Second))
		if _, err := rpc(control, "session.attach", M{"session_id": sid}); err != nil {
			t.Fatal(err)
		}
		result, err := rpc(control, "data.connect", M{"session_id": sid, "block_id": k, "subprotocol": dataProtocol, "data_ref_id": "terminal"})
		if err != nil {
			t.Fatal(err)
		}
		stream, err := dialDataStream(ctx, endpoint, dataProtocol)
		if err != nil {
			t.Fatal(err)
		}
		if supportsSnapshots {
			if _, err = greetDataStream(stream, str(result, "ticket"), dataProtocol); err != nil {
				t.Fatal(err)
			}
		} else {
			// Without libghostty the portable server accepts the ticket but
			// returns the protocol's "no snapshot" reply on this same channel.
			raw, err := base64.RawURLEncoding.DecodeString(str(result, "ticket"))
			if err != nil {
				t.Fatal(err)
			}
			stream.SetReadDeadline(time.Now().Add(3 * time.Second))
			if err = stream.WriteMessage(websocket.BinaryMessage, append([]byte{1}, raw...)); err != nil {
				t.Fatal(err)
			}
			kind, msg, err := stream.ReadMessage()
			if err != nil || kind != websocket.BinaryMessage || !bytes.Equal(msg, []byte{0x82, 2}) {
				t.Fatal(kind, msg, err)
			}
		}
		stream.Close()
		gracefulClose(control)
	}
}
