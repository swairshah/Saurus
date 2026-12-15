//go:build saurus_cli_comparison

package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestTailPairCLI(t *testing.T) {
	reference, local := os.Getenv("SAURUS_REFERENCE_CLI"), os.Getenv("SAURUS_CLI")
	if reference == "" || local == "" {
		t.Fatal("CLI comparison requires both executables")
	}
	f := setup(t)
	routeFixture(t, f.d)
	const url = "https://lab.private.ts.net"
	for _, state := range []M{{"state": "disabled"}, {"state": "running", "https": M{"state": "pending"}}, {"state": "running", "dns_name": "lab.private.ts.net", "https": M{"state": "available", "url": url}, "auth_url": "https://login.invalid/private"}} {
		f.d.tail.mu.Lock()
		f.d.tail.status = state
		f.d.tail.mu.Unlock()
		var grid string
		for _, cli := range []string{reference, local} {
			for _, opt := range [][]string{{"pair", "--json"}, {"pair"}} {
				ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
				cmd := exec.CommandContext(ctx, cli, append([]string{"-S", "unix://" + socketPath(), "--autostart=false", "server", "tailscale"}, opt...)...)
				cmd.Dir = t.TempDir()
				cmd.Env = []string{"HOME=" + cmd.Dir, "PATH=/usr/bin:/bin"}
				data, e := cmd.CombinedOutput()
				cancel()
				if str(obj(state, "https"), "url") == "" {
					want := "HTTPS is not ready"
					if str(state, "state") == "disabled" {
						want = "tailscale is off"
					}
					if e == nil || !strings.Contains(string(data), want) {
						t.Fatalf("%s %v: %s", cli, e, data)
					}
					continue
				}
				if e != nil || !strings.Contains(string(data), url) || strings.Contains(string(data), "login.invalid") {
					t.Fatalf("address unavailable or exposed sign-in URL: %v", e)
				}
				if len(opt) == 2 {
					payload := M{}
					if json.Unmarshal(data, &payload) != nil || len(payload) != 1 || str(payload, "url") != url {
						t.Fatal("unexpected JSON")
					}
				} else {
					parts := strings.Split(string(data), "\n\n")
					if len(parts) < 3 || !strings.Contains(parts[1], "█") {
						t.Fatal("no QR code")
					}
					if grid != "" && grid != parts[1] {
						t.Fatal("QR cells differ")
					}
					grid = parts[1]
				}
			}
		}
	}
}
