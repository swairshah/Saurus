package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestControlEndpoints(t *testing.T) {
	for input, want := range map[string][]string{
		"https://studio.home.ts.net/":      {"https://studio.home.ts.net:443", "https://studio.home.ts.net:7297"},
		"https://[::1]":                    {"https://[::1]:443", "https://[::1]:7297"},
		"https://[fe80::1%25en0]/":         {"https://[fe80::1%25en0]:443", "https://[fe80::1%25en0]:7297"},
		"https://studio.home.ts.net:443":   {"https://studio.home.ts.net:443"},
		"https://studio.home.ts.net:8443/": {"https://studio.home.ts.net:8443"},
	} {
		got, err := controlEndpoints(input)
		if err != nil || !slices.Equal(got, want) {
			t.Fatal(input, got, err)
		}
	}
	for _, bad := range []string{"https://dev:", "https://dev:0", "https://dev:65536", "https://dev?", "https://dev#", "https://user@dev", "https://dev/base", "http://dev", "https://bad:abc"} {
		if _, err := controlEndpoints(bad); err == nil {
			t.Errorf("accepted %s", bad)
		}
	}
}

// Route the two logical ports to private TLS listeners. Certificate and
// hostname checks remain enabled, and no system DNS or trust state changes.
func fixtureDialer(t *testing.T, routes map[string]*httptest.Server) websocket.Dialer {
	t.Helper()
	pool := x509.NewCertPool()
	for _, s := range routes {
		pool.AddCert(s.Certificate())
	}
	return websocket.Dialer{TLSClientConfig: &tls.Config{RootCAs: pool},
		NetDialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			_, port, err := net.SplitHostPort(address)
			if err != nil {
				return nil, err
			}
			target := routes[port]
			if target == nil {
				return nil, errors.New("unexpected port")
			}
			return (&net.Dialer{}).DialContext(ctx, network, target.Listener.Addr().String())
		},
	}
}

func TestRaceControlPort(t *testing.T) {
	for _, winner := range []string{"443", "7297"} {
		t.Run(winner, func(t *testing.T) {
			f := setup(t)
			waiting, closed := make(chan struct{}), make(chan struct{})
			slow := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				close(waiting)
				select {
				case <-r.Context().Done():
				case <-time.After(3 * time.Second):
					t.Error("stalled upgrade left open")
				}
				close(closed)
			}))
			defer slow.Close()
			mux := f.d.mux()
			ready := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				select {
				case <-waiting:
				case <-time.After(time.Second):
					t.Error("ports tried serially")
				}
				mux.ServeHTTP(w, r)
			}))
			defer ready.Close()
			routes := map[string]*httptest.Server{"443": slow, "7297": slow}
			routes[winner] = ready
			meta := M{"kind": "app"}
			c, ep, err := dialControl(t.Context(), "https://example.com", fixtureDialer(t, routes), &meta)
			if err != nil {
				t.Fatal(err)
			}
			defer gracefulClose(c)
			if ep != "https://example.com:"+winner || str(meta, "type") != "welcome" {
				t.Fatal(ep, meta)
			}
			select {
			case <-closed:
			case <-time.After(time.Second):
				t.Fatal("losing connection leaked")
			}
			if _, err := rpc(c, "session.list", M{}); err != nil {
				t.Fatal("winning connection closed early", err)
			}
		})
	}
}

func TestSingleClientHello(t *testing.T) {
	var opened, hellos atomic.Int32
	both := make(chan struct{})
	done := make(chan struct{}, 2)
	s := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() { done <- struct{}{} }()
		if opened.Add(1) == 2 {
			close(both)
		}
		select {
		case <-both:
		case <-time.After(time.Second):
			t.Error("two upgrades expected")
			return
		}
		up := websocket.Upgrader{Subprotocols: []string{controlProtocol}}
		c, e := up.Upgrade(w, r, nil)
		if e != nil {
			return
		}
		defer c.Close()
		c.SetReadDeadline(time.Now().Add(2 * time.Second))
		var hello M
		if c.ReadJSON(&hello) == nil {
			hellos.Add(1)
			if str(obj(hello, "client"), "kind") != "app" {
				t.Error("missing client identity")
			}
			c.WriteJSON(M{"type": "welcome"})
		}
	}))
	defer s.Close()
	meta := M{"kind": "app"}
	c, _, err := dialControl(t.Context(), "https://example.com", fixtureDialer(t, map[string]*httptest.Server{"443": s, "7297": s}), &meta)
	if err != nil {
		t.Fatal(err)
	}
	c.Close()
	for range 2 {
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Fatal("unclosed handler")
		}
	}
	if hellos.Load() != 1 {
		t.Fatalf("sent %d hellos", hellos.Load())
	}
}

func TestControlValidationAndCancellation(t *testing.T) {
	f := setup(t)
	root := httptest.NewTLSServer(f.d.mux())
	defer root.Close()
	d := fixtureDialer(t, map[string]*httptest.Server{"443": root, "7297": root})
	if _, _, err := dialControl(t.Context(), "https://wrong.invalid", d, nil); err == nil || !strings.Contains(err.Error(), "certificate") {
		t.Fatal("accepted mismatched TLS identity", err)
	}
	if _, _, err := dialControl(t.Context(), "https://example.com:8443", d, nil); err == nil || !strings.Contains(err.Error(), "unexpected port") {
		t.Fatal("overrode explicit port", err)
	}
	canceled, cancel := context.WithCancel(t.Context())
	cancel()
	if _, _, err := dialControl(canceled, "https://example.com", d, nil); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

// check_host_ports.py supplies only sockets and block IDs from its own
// temporary servers. Exercise both channels through a real TLS reverse proxy.
func TestHostPortAttachment(t *testing.T) {
	socket := os.Getenv("SAURUS_TEST_TLS_SOCKET")
	if socket == "" {
		t.Skip("requires a private endpoint")
	}
	u, _ := url.Parse("http://localhost")
	proxy := httputil.NewSingleHostReverseProxy(u)
	proxy.Transport = &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", socket)
	}}
	root := httptest.NewTLSServer(proxy)
	defer root.Close()
	web := httptest.NewTLSServer(http.NotFoundHandler())
	defer web.Close()
	d := fixtureDialer(t, map[string]*httptest.Server{"443": web, "7297": root})
	meta := M{"kind": "app"}
	ctrl, ep, err := dialControl(t.Context(), "https://example.com", d, &meta)
	if err != nil {
		t.Fatal(err)
	}
	defer gracefulClose(ctrl)
	if ep != "https://example.com:7297" {
		t.Fatal(ep)
	}
	ctrl.SetReadDeadline(time.Now().Add(4 * time.Second))
	sid := os.Getenv("SAURUS_TEST_TLS_SESSION")
	if _, err = rpc(ctrl, "session.attach", M{"session_id": sid}); err != nil {
		t.Fatal(err)
	}
	reply, err := rpc(ctrl, "data.connect", M{"session_id": sid, "block_id": os.Getenv("SAURUS_TEST_TLS_BLOCK"), "subprotocol": dataProtocol, "data_ref_id": "terminal"})
	if err != nil {
		t.Fatal(err)
	}
	d.Subprotocols = []string{dataProtocol}
	stream, _, err := d.DialContext(t.Context(), websocketURL(ep, "data"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.Close()
	if _, err = greetDataStream(stream, str(reply, "ticket"), dataProtocol); err != nil {
		t.Fatal(err)
	}
	stream.SetReadDeadline(time.Now().Add(4 * time.Second))
	if _, msg, err := stream.ReadMessage(); err != nil || !strings.HasPrefix(string(msg), "GHOSTSNP") {
		t.Fatalf("no terminal snapshot: %v (%d bytes)", err, len(msg))
	}
}
