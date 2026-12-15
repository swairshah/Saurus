package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestWebOriginPatterns(t *testing.T) {
	for raw, want := range map[string]string{"https://App.Example.org/": "https://app.example.org", "https://*.Example.org:443": "https://*.example.org", "http://localhost:3000": "http://localhost:3000", "http://[::1]:3000": "http://[::1]:3000", "http://127.0.0.1:80": "http://127.0.0.1"} {
		got, e := normalizeOrigin(raw, true)
		if e != nil || got != want {
			t.Errorf("%s = %q, %v", raw, got, e)
		}
	}
	for _, bad := range []string{"*", "null", "https://*.com", "https://*.co.uk", "https://*.github.io", "https://*.127.0.0.1", "https://*.*.example.org", "https://example.org:", "https://example.org:65536", "https://example.org:0", "https://example.org/path", "http://app.example.org", "https://user:pass@app.example.org", "https://example.org?", "https://example.org#", "https://a.invalid,https://b.invalid", "https://%65xample.org", "https://example.org.", "https://a..org", "https://.app.invalid", "https://[abc]", "file:///tmp/index.html", "https://example.org\n"} {
		if _, e := normalizeOrigin(bad, true); e == nil {
			t.Error("accepted", bad)
		}
	}
	patterns := "http://localhost:3000,https://*.example.org,https://*.example.org"
	options, e := parseServerOptions(map[string]string{originFlag: patterns})
	if e != nil || len(options.origins) != 2 {
		t.Fatal("repeated option", e)
	}
	request, e := serverStart(map[string]string{originFlag: patterns}, nil)
	if e != nil || !slices.Contains(request.flags, originFlag+"=https://*.example.org") || !slices.Contains(request.flags, originFlag+"=http://localhost:3000") {
		t.Fatal("detached launch", e)
	}
	if serviceArgs([]string{originFlag, "https://*.example.org", originFlag + "=http://localhost:3000"}) != nil || serviceArgs([]string{originFlag, "*"}) == nil {
		t.Fatal("service argument mismatch")
	}
}

func TestBrowserStreamOrigins(t *testing.T) {
	f := setup(t)
	if e := f.d.web.load([]string{"https://*.example.org", "https://app.example.net:8443", "http://localhost:3000"}); e != nil {
		t.Fatal(e)
	}
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	for path, protocol := range map[string]string{"/api/control": "rex.control.v1", "/api/data": dataProtocol} {
		dd := websocket.Dialer{Subprotocols: []string{protocol}, HandshakeTimeout: 3 * time.Second}
		for _, tc := range []struct {
			values []string
			want   bool
		}{
			{nil, true}, {[]string{"https://studio.example.org"}, true}, {[]string{"https://app.example.net:8443"}, true},
			{[]string{"http://localhost:3000"}, true}, {[]string{"https://example.org"}, false},
			{[]string{"https://a.b.example.org"}, false}, {[]string{"https://foo.example.org.example.net"}, false},
			{[]string{"https://app.example.net"}, false}, {[]string{"https://foo.example.org:8080"}, false},
			{[]string{"https://*.example.org"}, false}, {[]string{"null"}, false},
			{[]string{"https://foo.example.org", "https://studio.example.org"}, false},
			{[]string{"http://localhost:4000"}, false},
		} {
			h := http.Header{}
			for _, value := range tc.values {
				h.Add("Origin", value)
			}
			c, res, e := dd.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+path, h)
			if c != nil {
				c.Close()
			}
			if res != nil {
				res.Body.Close()
			}
			if tc.want != (e == nil) || !tc.want && (res == nil || res.StatusCode != 403) {
				t.Errorf("%s %q: %v", path, tc.values, e)
			}
		}
	}
}

func TestOriginChangesAfterRestart(t *testing.T) {
	f := setup(t)
	flags := []string{"https://fixed.example.net"}
	f.d.opts.origins = flags
	if e := f.d.web.load(flags); e != nil {
		t.Fatal(e)
	}
	req := httptest.NewRequest("GET", "/api/control", nil)
	req.Header.Set("Origin", "https://studio.example.org")
	if f.d.checkOrigin(req) {
		t.Fatal("unexpected origin")
	}
	p := M{"operation": "add", "instance_id": f.d.instance, "pattern": "https://*.example.org"}
	for _, peer := range []*Peer{{remote: &transportPeer{}}, f.p} {
		if _, e := f.d.call(peer, "saurus.origins", p); e == nil {
			t.Fatal("allowed editing without local credentials")
		}
	}
	f.p.local = M{"transport": "unix"}
	for range 2 {
		result := f.call("saurus.origins", p)
		if !flag(result, "restart_required", false) || len(list(result, "configured")) != 1 || f.d.checkOrigin(req) {
			t.Fatal("premature update", result)
		}
	}
	st, e := os.Stat(filepath.Join(stateDir(), "web-origins.json"))
	if e != nil || st.Mode().Perm()&0077 != 0 {
		t.Fatal("settings file", e)
	}
	if e := f.d.web.load(flags); e != nil || !f.d.checkOrigin(req) {
		t.Fatal("missing origin", e)
	}
	if flag(f.d.originStatus(), "restart_required", false) {
		t.Fatal("restart mismatch")
	}
	p["operation"] = "remove"
	f.call("saurus.origins", p)
	if !f.d.checkOrigin(req) {
		t.Fatal("removal before restart")
	}
	if e := f.d.web.load(flags); e != nil || f.d.checkOrigin(req) {
		t.Fatal("origin persisted", e)
	}
	req.Header.Set("Origin", flags[0])
	if !f.d.checkOrigin(req) {
		t.Fatal("lost server option")
	}
	req.URL.Path = "/api/pair"
	if f.d.checkOrigin(req) {
		t.Fatal("browser pairing should be denied")
	}
}
