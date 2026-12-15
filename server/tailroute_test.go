package main

import (
	"context"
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
