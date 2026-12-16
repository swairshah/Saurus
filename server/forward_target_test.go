package main

import (
	"strings"
	"testing"
)

func TestForwardTargets(t *testing.T) {
	for _, row := range []struct{ mode, input, dst, output string }{
		{"open", "3000", "localhost:3000", "http://localhost:8888"},
		{"open", "https://dev.local/a%2Fb?q=one%20two#part", "dev.local:443", "https://localhost:8888/a%2Fb?q=one%20two#part"},
		{"open", "postgres://test@db/app", "db:5432", "postgres://test@localhost:8888/app"},
		{"share", "ssh://localhost", "localhost:22", "ssh://localhost:8888"},
		{"share", "[::1]:4000", "[::1]:4000", "localhost:8888"},
		{"share", "6379", "localhost:6379", "localhost:8888"},
		{"share", "custom://[::1]:42/data", "[::1]:42", "custom://localhost:8888/data"},
	} {
		target, err := parseForwardTarget(row.mode, row.input, nil)
		if err != nil {
			t.Fatal(row.input, err)
		}
		link, err := target.published("127.0.0.1:8888")
		if err != nil || target.address != row.dst || link != row.output || target.open != !target.share || target.bind != "127.0.0.1:0" {
			t.Errorf("%s: %#v URL %q %v", row.input, target, link, err)
		}
	}
	for _, input := range []string{"block:1234", "01234", "dev console"} {
		target, err := parseForwardTarget("open", input, map[string]string{"--url-only": "true"})
		if err != nil || target.open || target.block != input {
			t.Fatal(target, err)
		}
	}
	for _, input := range []string{"123\n", "file:///var/empty", "http://localhost:0", "http://localhost:65536", "unknown://localhost", "noport", "[::1]:-3"} {
		if _, err := parseForwardTarget("share", input, nil); err == nil {
			t.Errorf("accepted %q", input)
		}
	}
}

func TestForwardPortChoice(t *testing.T) {
	entry := func(ip string, n int) M { return M{"protocol": "tcp", "address": ip, "port": float64(n)} }
	a, b := entry("::", 4200), entry("0.0.0.0", 4200)
	for _, rows := range [][]any{{a, b}, {b, a}, {b, b}} {
		if got, e := blockForwardAddress("site", M{"ports": rows}); e != nil || got != "127.0.0.1:4200" {
			t.Error(got, e)
		}
	}
	if _, e := blockForwardAddress("site", M{"ports": []any{a, entry("::1", 5000)}}); e == nil || !strings.Contains(e.Error(), "4200") || !strings.Contains(e.Error(), "5000") {
		t.Fatal(e)
	}
}
