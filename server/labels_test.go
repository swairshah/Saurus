package main

import (
	"maps"
	"strings"
	"testing"
)

func TestClientPresence(t *testing.T) {
	peer := &Peer{}
	for _, tc := range []struct{ hello, info M }{
		{M{"kind": "app", "platform": "macos", "ignored": true}, M{"kind": "app", "platform": "macos"}},
		{M{"kind": "gui", "platform": "darwin"}, M{"kind": "other", "platform": "other"}},
		{M{"kind": "agent", "name": "Lab", "platform": "web"}, M{"kind": "agent", "name": "Lab", "platform": "web"}},
		{M{"label": "  Studio  "}, M{"label": "Studio"}},
		{M{"label": strings.Repeat("界", 22)}, M{"label": strings.Repeat("界", 21)}},
		{M{"label": "A\nB", "version": "1"}, M{"version": "1"}},
		{M{"label": "", "kind": "", "extra": "ignored"}, nil},
	} {
		peer.readClientInfo(tc.hello)
		got, present := peer.summary()["info"].(M)
		if present != (tc.info != nil) || !maps.Equal(got, tc.info) {
			t.Errorf("hello %v: got %v, want %v", tc.hello, got, tc.info)
		}
	}
}

func TestClientLabelChanges(t *testing.T) {
	f := setup(t)
	f.p.readClientInfo(M{"name": "Lab", "label": "  First "})
	if f.d.client(f.p, "First") != f.p {
		t.Fatal("initial label is missing from client lookup")
	}
	exact := strings.Repeat("é", 32)
	f.call("client.set_label", M{"label": "  " + exact + " "})
	for _, invalid := range []any{exact + "x", "bad\nlabel", 12} {
		if _, err := f.d.call(f.p, "client.set_label", M{"label": invalid}); err == nil || f.p.Label != exact {
			t.Fatalf("invalid update changed label: %q, %v", f.p.Label, err)
		}
	}
	f.call("client.set_label", M{"label": ""})
	if _, present := obj(f.p.summary(), "info")["label"]; present || f.d.client(f.p, "First") != nil {
		t.Fatal("clearing the label restored the initial value")
	}
}

func TestValidateLabelsBeforeSpawning(t *testing.T) {
	f := setup(t)
	invalid := strings.Repeat("界", 129)
	for _, input := range []M{
		{"label": invalid},
		{"label": 123},
		{"initial_windows": []any{M{"layout": leaf("/bin/cat")}, M{"window_label": "a\tb"}}},
		{"layout": M{"split": M{"before": leaf("/bin/cat"), "after": M{"block": M{"label": invalid}}}}},
	} {
		if _, err := f.d.call(f.p, "session.create", input); err == nil {
			t.Fatal("accepted invalid label")
		}
		if len(f.d.Sessions) != 0 || len(f.d.blocks) != 0 {
			t.Fatal("partially created a session")
		}
	}
}

func TestSessionDefaultAfterRename(t *testing.T) {
	f := setup(t)
	reserved := map[string]bool{}
	for range 30 {
		r := f.call("session.create", M{"label": "  lab  "})
		sid := str(r, "session_id")
		if f.d.session(sid).Label != "lab" {
			t.Fatal("initial label was not trimmed")
		}
		f.call("session.set_label", M{"session_id": sid, "label": ""})
		name := f.d.session(sid).Label
		if name == "" || reserved[name] || name != defaultSessionName(sid) {
			t.Fatalf("invalid generated name %q", name)
		}
		reserved[name] = true
		f.call("session.set_label", M{"session_id": sid, "label": "other"})
	}
}
