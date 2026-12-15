package main

import "testing"

func TestSSHAddresses(t *testing.T) {
	for key, expect := range map[string]sshAddress{
		"work":                     {host: "work"},
		"ssh://me@my-host.example": {user: "me@", host: "my-host.example"},
		"ssh://127.0.0.1:4567":     {host: "127.0.0.1", port: "4567"},
		"ssh://me@[::1]:2222":      {user: "me@", host: "::1", port: "2222"},
		"ssh://[2001:db8::1]":      {host: "2001:db8::1"},
	} {
		result, e := parseSSH(key)
		if e != nil || result != expect {
			t.Errorf("%s %v %v", key, result, e)
		}
	}
	for _, key := range []string{"ssh://", "me@", "ssh://user:pass@my-host", "-o", "ssh://name:", "host:0", "host:65536", "host:port", "[not-an-ip]", "ssh://host/dir", "ssh://a@b@c", "ssh://x\nx", "ssh://a b", "user@-host"} {
		if _, e := parseSSH(key); e == nil {
			t.Errorf("accepted %s", key)
		}
	}
}
func TestSSHCommand(t *testing.T) {
	value := remoteCommand([]string{"run", "--", "tool", "-S", "a' b", "", "界"})
	if value != "saurus 'run' '--' 'tool' '-S' 'a'\\'' b' '' '界'" {
		t.Fatal(value)
	}
}
