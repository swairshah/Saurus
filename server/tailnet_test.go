package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
)

func TestNetworkDefaultsAndIdentity(t *testing.T) {
	f := setup(t)
	status := f.call("server.status", M{})
	if str(obj(status, "tailscale"), "state") != "disabled" || len(list(status, "listeners")) != 1 {
		t.Fatal(status)
	}
	for _, method := range []string{"server.pairing.open", "server.tailscale.login", "server.tailscale.rename"} {
		if _, err := f.d.call(f.p, method, M{}); err == nil {
			t.Fatal(method)
		}
	}
	if _, err := f.d.call(f.p, "server.tailscale.enable", M{"hostname": "bad name"}); err == nil {
		t.Fatal("invalid node name")
	}
	if _, err := os.Stat(filepath.Join(stateDir(), "tailnet")); !os.IsNotExist(err) {
		t.Fatal("unexpected network state")
	}
	for _, v := range []string{"http://server", "https://x@y", "https://x?token=abc", "https://evil.test/api/control", "https://#", "https://server/../"} {
		if _, e := validateEndpoint(v); e == nil {
			t.Errorf("accepted endpoint %s", v)
		}
	}
	st := &ipnstate.Status{Self: &ipnstate.PeerStatus{UserID: 101, DNSName: "saurus.example.ts.net."}, BackendState: "Running", CertDomains: []string{"saurus.example.ts.net"}}
	if !sameOwner(st, &tailcfg.Node{User: 101}) || sameOwner(st, &tailcfg.Node{User: 202}) || sameOwner(st, &tailcfg.Node{User: 101, Tags: []string{"tag:server"}}) || sameOwner(nil, nil) {
		t.Fatal("incorrect ownership")
	}
	if str(obj(tailState(st, false, true), "https"), "url") != "https://saurus.example.ts.net" {
		t.Fatal("wrong TLS address")
	}
	remote := &Peer{remote: &transportPeer{ctx: context.Background(), principal: "ts:test"}}
	if _, e := f.d.call(remote, "server.tailscale.enable", M{}); e == nil {
		t.Fatal("remote admin allowed")
	}
}
func TestLocalMethodAdmission(t *testing.T) {
	f := setup(t)
	outside := &Peer{remote: &transportPeer{ctx: context.Background(), principal: "ts:peer"}}
	methods := f.call("help.all", M{})
	count := 0
	for _, entry := range asMaps(methods, "methods") {
		method := str(entry, "name")
		if !flag(entry, "local", false) {
			continue
		}
		count++
		_, e := f.d.call(outside, method, M{})
		if denial, ok := e.(*requestError); !ok || denial.status != 403 || denial.code != "forbidden" {
			t.Errorf("remote %s error %v", method, e)
		}
	}
	if count != 14 {
		t.Errorf("local methods %d", count)
	}
	if _, e := f.d.call(outside, "server.version", M{}); e != nil {
		t.Fatal(e)
	}
}

func TestHTTPSClient(t *testing.T) {
	f := setup(t)
	root := httptest.NewTLSServer(f.d.mux())
	defer root.Close()
	dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}, TLSClientConfig: root.Client().Transport.(*http.Transport).TLSClientConfig}
	c, e := handshake(dialer, "wss"+strings.TrimPrefix(root.URL, "https")+"/api/control", nil)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	if _, e := rpc(c, "session.list", M{}); e != nil {
		t.Fatal(e)
	}
}

func TestLocalPairingAndRevocation(t *testing.T) {
	f := setup(t)
	f.d.tail.status = M{"state": "running", "https": M{"state": "available", "url": "https://saurus.example.ts.net"}}
	create := func() string {
		link := str(f.call("server.pairing.open", M{"name": "test"}), "link")
		u, e := url.Parse(link)
		if e != nil || u.Scheme != "saurus" || u.Query().Get("n") != "test" {
			t.Fatal("invalid pairing link")
		}
		return u.Query().Get("t")
	}
	request := func(id, token string) int {
		req := httptest.NewRequest("POST", "/api/pair", bytes.NewReader(encoded(M{"name": "laptop", "token": token})))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.d.pairRequest(rec, req, id)
		if rec.Code == 200 {
			var v M
			json.Unmarshal(rec.Body.Bytes(), &v)
			if len(str(v, "code")) != 6 {
				t.Fatal("missing code")
			}
		}
		return rec.Code
	}
	first := create()
	token := create()
	if request("ts:a", first) != 403 || request("ts:a", token) != 200 || request("ts:b", token) != 409 {
		t.Fatal("bad pairing window")
	}
	if _, _, ok := f.d.authorization(context.Background(), "ts:a", false); ok {
		t.Fatal("access before confirmation")
	}
	if _, err := f.d.call(f.p, "server.pairing.open", M{}); err == nil {
		t.Fatal("replaced the pending request from a second client")
	}
	f.call("server.pairing.reject", M{"device_id": "ts:a"})
	if request("ts:b", token) != 200 {
		t.Fatal("rejected request closed window")
	}
	f.call("server.pairing.confirm", M{"device_id": "ts:b"})
	if request("ts:c", token) != 403 {
		t.Fatal("accepted already used link")
	}
	ctx, release, ok := f.d.authorization(context.Background(), "ts:b", false)
	if !ok {
		t.Fatal("lost approval")
	}
	defer release()
	var restored pairingState
	if e := restored.load(); e != nil || restored.device("ts:b") == nil {
		t.Fatal("missing persistent approval", e)
	}
	data, _ := os.ReadFile(filepath.Join(stateDir(), "paired.json"))
	if bytes.Contains(data, []byte(token)) {
		t.Fatal("persisted pairing token")
	}
	f.call("server.pairing.remove", M{"device_id": "ts:b"})
	select {
	case <-ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("removal did not revoke access")
	}
	token = create()
	f.d.pair.until = time.Now().Add(-time.Second)
	if request("ts:c", token) != 403 {
		t.Fatal("expired link")
	}
}
