//go:build linux && saurus_tail_lab

package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

// Only the network-isolated guest runs this test. Its local control, DERP
// and STUN services and both ephemeral peers use the loopback interface.
func TestOfflineTailnet(t *testing.T) {
	if os.Getenv("SAURUS_TEST_OFFLINE") != "1" {
		t.Skip("requires the offline release VM")
	}
	links, err := net.Interfaces()
	if err != nil {
		t.Fatal(err)
	}
	for _, link := range links {
		if link.Flags&net.FlagLoopback == 0 && link.Flags&net.FlagUp != 0 {
			t.Fatalf("unexpected network interface %s", link.Name)
		}
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(context.Background(), 28*time.Second)
	defer cancel()
	ctl := &testcontrol.Server{
		DERPMap:   integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1"),
		DNSConfig: &tailcfg.DNSConfig{Proxied: true}, MagicDNSDomain: "private.ts.net", Logf: logger.Discard,
	}
	ctl.HTTPTestServer = httptest.NewUnstartedServer(ctl)
	ctl.HTTPTestServer.Start()
	t.Cleanup(ctl.HTTPTestServer.Close)
	join := func(name string) (*tsnet.Server, netip.Addr) {
		node := &tsnet.Server{Dir: t.TempDir(), Store: new(mem.Store), Hostname: name, ControlURL: ctl.HTTPTestServer.URL, Ephemeral: true, Logf: logger.Discard, UserLogf: logger.Discard}
		t.Cleanup(func() { node.Close() })
		st, e := node.Up(ctx)
		if e != nil {
			t.Fatal(name, e)
		}
		return node, st.TailscaleIPs[0]
	}
	dest, ip := join("remote")
	listener, e := dest.Listen("tcp", ":8765")
	if e != nil {
		t.Fatal(e)
	}
	remote := setup(t)
	rc, e := dest.LocalClient()
	if e != nil {
		t.Fatal(e)
	}
	rts := &remote.d.tail
	rts.node, rts.client, rts.status = dest, rc, M{"state": "running"}
	allow := func(value bool) {
		remote.call("saurus.tailnet.policy", M{"instance_id": remote.d.instance, "field": "allow_tailnet_members", "value": value})
	}
	defer allow(false)
	// The offline control plane has no certificate authority. Pin a one-use
	// certificate for the peer name and leave normal TLS verification on.
	pub, priv, e := ed25519.GenerateKey(rand.Reader)
	if e != nil {
		t.Fatal(e)
	}
	cert := x509.Certificate{SerialNumber: big.NewInt(1), DNSNames: []string{"remote.private.ts.net"}, NotBefore: time.Now().Add(-time.Minute), NotAfter: time.Now().Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, e := x509.CreateCertificate(rand.Reader, &cert, &cert, pub, priv)
	if e != nil {
		t.Fatal(e)
	}
	leaf, e := x509.ParseCertificate(der)
	if e != nil {
		t.Fatal(e)
	}
	roots := x509.NewCertPool()
	roots.AddCert(leaf)
	srv := http.Server{Handler: remote.d.tailHandler(ctx, rc), TLSConfig: &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: priv}}}}
	go srv.ServeTLS(listener, "", "")
	defer srv.Close()
	src, _ := join("desktop")
	client, e := src.LocalClient()
	if e != nil {
		t.Fatal(e)
	}
	local := setup(t)
	routeFixture(t, local.d)
	ts := &local.d.tail
	ts.mu.Lock()
	ts.node = src
	ts.client = client
	ts.status = M{"state": "running"}
	ts.mu.Unlock()
	defer func() { ts.mu.Lock(); ts.configureRoutes(false, false); ts.mu.Unlock() }()
	enable := func(out bool) {
		got := local.call("server.tailscale.enable", M{"outbound": out, "allow_tailnet_members": false})
		if flag(obj(got, "tailscale"), "outbound", false) != out {
			t.Fatal(got)
		}
	}
	for {
		st, e := client.Status(ctx)
		if e != nil {
			t.Fatal(e)
		}
		if addr, ok := peerAddress(st, "remote"); ok && addr == ip {
			break
		}
		select {
		case <-ctx.Done():
			t.Fatal("no matching peer")
		case <-time.After(50 * time.Millisecond):
		}
	}
	enable(true)
	dd := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, HandshakeTimeout: 6 * time.Second, NetDialContext: dialHost, TLSClientConfig: &tls.Config{RootCAs: roots}}
	const url = "wss://remote.private.ts.net:8765/api/control"
	// The two machines have different owners. Both the initial policy
	// and a later revocation must reject a fresh connection.
	denied := func() bool {
		c, res, err := dd.DialContext(ctx, url, nil)
		if c != nil {
			c.Close()
			t.Fatal("member was admitted")
		}
		if res != nil {
			defer res.Body.Close()
		}
		return err != nil && res != nil && res.StatusCode == http.StatusForbidden
	}
	for {
		if denied() {
			break
		}
		select {
		case <-ctx.Done():
			t.Fatal("did not receive initial denial")
		case <-time.After(150 * time.Millisecond):
		}
	}
	connect := func() *websocket.Conn {
		c, e := handshake(dd, url, nil)
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { c.Close() })
		c.SetReadDeadline(time.Now().Add(4 * time.Second))
		return c
	}
	allow(true)
	first, second := connect(), connect()
	second.Close()
	if !deniedAfterOrigin(ctx, dd, url) {
		t.Fatal("origin bypass")
	}
	if _, err := rpc(first, "saurus.tailnet.policy", M{"field": "outbound", "instance_id": remote.d.instance, "value": true}); err == nil || !strings.Contains(err.Error(), "local server") {
		t.Fatal("remote admin", err)
	}
	third := connect()
	allow(false)
	for _, c := range []*websocket.Conn{first, third} {
		if _, _, err := c.ReadMessage(); err == nil || os.IsTimeout(err) {
			t.Fatal("member still connected", err)
		}
	}
	if !denied() {
		t.Fatal("missing denial after revocation")
	}
	allow(true)
	conn := connect()
	got, e := rpc(conn, "server.status", M{})
	if e != nil || str(got, "instance_id") != remote.d.instance {
		t.Fatalf("wrong endpoint: %v", e)
	}
	for _, h := range []string{ip.String(), "remote", "remote.private.ts.net"} {
		if _, ok, e := viaTailnet(ctx, net.JoinHostPort(h, "8765"), true); e != nil || !ok {
			t.Fatal(h, e)
		}
	}
	enable(false)
	if _, _, e = conn.ReadMessage(); e == nil || os.IsTimeout(e) {
		t.Fatal("outbound still connected", e)
	}
	if _, ok, e := viaTailnet(ctx, "remote:8765", true); e != nil || ok {
		t.Fatal("unexpected route", e)
	}
	fmt.Println("Two offline tsnet nodes verified TLS, independent clients, member revocation, a Saurus API request and outbound revocation.")
}
func deniedAfterOrigin(ctx context.Context, dd websocket.Dialer, url string) bool {
	c, res, err := dd.DialContext(ctx, url, http.Header{"Origin": {"https://example.invalid"}})
	if c != nil {
		c.Close()
	}
	if res != nil {
		defer res.Body.Close()
	}
	return err != nil && res != nil && res.StatusCode == 403
}
