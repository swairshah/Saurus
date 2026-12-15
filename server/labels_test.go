package main

import (
	"strings"
	"testing"
)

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
