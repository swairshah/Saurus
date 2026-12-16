package main

import "testing"

func TestForwardAddresses(t *testing.T) {
	for _, check := range []struct{ spec, bind, target string }{
		{"0:dev.internal:443", "127.0.0.1:0", "dev.internal:443"},
		{"localhost:8080:localhost:3000", "127.0.0.1:8080", "localhost:3000"},
		{"[::1]:1234:[2001:db8::4]:80", "[::1]:1234", "[2001:db8::4]:80"},
		{"[::1]:0:/tmp/service.sock", "[::1]:0", "/tmp/service.sock"},
		{"/tmp/local.sock:[::1]:10001", "/tmp/local.sock", "[::1]:10001"},
		{"*:8000:127.0.0.1:9000", ":8000", "127.0.0.1:9000"},
	} {
		a, b, err := parseForward(check.spec, false)
		if err != nil {
			t.Fatal(check.spec, err)
		}
		_, bind, _ := forwardEndpoint(a, true)
		_, target, _ := forwardEndpoint(b, false)
		if bind != check.bind || target != check.target {
			t.Errorf("%s: %s -> %s", check.spec, bind, target)
		}
	}
	for _, s := range []string{"0:*:3000", "::1:80", "1:[::1:4", "1:foo bar:443", "0::80", "0:localhost:0", "0:foo:65536", "1:example.com:2:", "localhost::8080:443"} {
		if _, _, err := parseForward(s, false); err == nil {
			t.Errorf("accepted invalid %q", s)
		}
	}
}
