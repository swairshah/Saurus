package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"tailscale.com/client/local"
	"tailscale.com/tsnet"
)

func TestTailCommandOptions(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "one time")
	if err := os.WriteFile(file, []byte("test-only-key\n"), 0600); err != nil {
		t.Fatal(err)
	}
	args := map[string]string{"--tailscale": "true", "--tailscale-hostname": "project", "--tailscale-allow-tailnet-members": "true", "--tailscale-outbound": "true", "--tailscale-auth-key-file": file, "--tailscale-advertise-tag": "tag:lab,tag:work", "--tailscale-control-url": "https://lab.invalid"}
	opt, e := parseServerOptions(args)
	if e != nil || !opt.tail.start {
		t.Fatal(e)
	}
	p, e := opt.tail.parameters()
	if e != nil || !flag(p, "allow_tailnet_members", false) || !flag(p, "outbound", false) || str(p, "auth_key") != "test-only-key" || !slices.Equal(list(p, "advertise_tags"), []any{"tag:lab", "tag:work"}) {
		t.Fatal("startup parameters", e)
	}
	method, params, e := tailRequest("on", "", map[string]string{"--hostname": "project", "--allow-tailnet-members": "true", "--outbound": "true", "--auth-key-file": file, "--advertise-tag": "tag:lab,tag:work", "--control-url": "https://lab.invalid"})
	if e != nil || method != "server.tailscale.enable" || string(encoded(p)) != string(encoded(params)) {
		t.Fatal("CLI and startup flags differ", e)
	}
	launch, e := serverStart(args, nil)
	if e != nil || strings.Contains(strings.Join(launch.flags, " "), "test-only-key") {
		t.Fatal("detached server included secret", e)
	}
	launch, e = serverStart(map[string]string{"--tailscale": "true", "--tailscale-auth-key-file": "local-file"}, nil)
	path, _ := filepath.Abs("local-file")
	if e != nil || !slices.Contains(launch.flags, "--tailscale-auth-key-file="+path) {
		t.Fatal("unresolved detached path", e)
	}
	if err := serviceArgs([]string{"--tailscale", "--tailscale-auth-key-file", file, "--tailscale-allow-tailnet-members", "--tailscale-advertise-tag", "tag:one", "--tailscale-advertise-tag=tag:two"}); err != nil {
		t.Fatal(err)
	}
	for _, values := range [][]string{{"--tailscale-auth-key-file=-"}, {"--tailscale-auth-key-file", "relative"}, {"--tailscale-advertise-tag", "tag:admin"}, {"--tailscale-allow-tailnet-members", "--tailscale-advertise-tag", "bad", "--tailscale-advertise-tag=tag:one"}, {"--tailscale-control-url=http://lab.invalid"}, {"--tailscale-hostname=not.a.label"}, {"--tailscale-outbound=maybe"}} {
		if err := serviceArgs(values); err == nil {
			t.Fatal("accepted invalid service flag", values)
		}
	}
	for _, value := range []string{"", "  ", "invalid key\n", "two\nlines", "key\x00", strings.Repeat("k", 8193)} {
		if err := os.WriteFile(file, []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
		if _, e = opt.tail.parameters(); e == nil || e.Error() != "expected one Tailscale auth key" {
			t.Fatal("malformed key accepted or disclosed")
		}
	}
}

func TestTailPolicyChange(t *testing.T) {
	f := setup(t)
	update := M{"field": "outbound", "value": true, "instance_id": f.d.instance}
	const policy = "saurus.tailnet.policy"
	if _, e := f.d.call(f.p, policy, update); e == nil {
		t.Fatal("stale toggle started enrollment")
	}
	ts := &f.d.tail
	ts.status = M{"state": "running"}
	ts.node = &tsnet.Server{}
	ts.client = &local.Client{}
	ts.host = "original"
	f.call("server.tailscale.enable", M{"hostname": "another", "allow_tailnet_members": true, "outbound": false})
	members := ts.members
	if members == nil || ts.host != "original" || ts.route != nil {
		t.Fatal("restarted node")
	}
	f.call(policy, update)
	route := ts.route
	if !ts.allow || route == nil || ts.members != members {
		t.Fatal("lost grant")
	}
	f.call(policy, M{"field": "allow_tailnet_members", "value": false, "instance_id": f.d.instance})
	if ts.allow || members.Err() == nil || ts.route != route {
		t.Fatal("stale grant or lost route")
	}
	for _, p := range []M{{"field": "outbound", "value": false, "instance_id": "different"}, {"field": "bad", "value": false, "instance_id": f.d.instance}, {"field": "outbound", "value": "false", "instance_id": f.d.instance}} {
		if _, e := f.d.call(f.p, policy, p); e == nil {
			t.Fatal("accepted malformed update")
		}
	}
	if _, e := f.d.call(&Peer{remote: &transportPeer{}}, policy, update); e == nil {
		t.Fatal("remote policy update")
	}
	if _, e := f.d.call(f.p, "server.tailscale.enable", M{"outbound": "true"}); e == nil {
		t.Fatal("accepted string")
	}
	result := f.call("server.tailscale.enable", M{"allow_tailnet_members": false})
	if route.life.Err() == nil || obj(result, "tailscale")["outbound"] != nil {
		t.Fatal("outbound remained on")
	}
}

func TestTailAddressOnly(t *testing.T) {
	for _, v := range []string{"http://lab", "https://user:pass@lab.invalid", "https://lab.invalid?key=secret", "saurus://pair?key=secret", "https://lab.invalid/redirect"} {
		if _, e := tailAddress(M{"state": "running", "https": M{"state": "available", "url": v}}); e == nil {
			t.Fatalf("unexpected QR address %q", v)
		}
	}
}
