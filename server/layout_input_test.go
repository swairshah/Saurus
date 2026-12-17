package main

import (
	"strings"
	"testing"
)

func TestPublicLayoutPreflight(t *testing.T) {
	f := setup(t)
	f.p.revision = 41
	// If construction starts too early, the first pane fails to launch and
	// masks the actual validation error from the last pane.
	first := M{"layout": leaf(t.TempDir() + "/missing-executable")}
	terminalNode := func(opts M) M {
		return M{"block": M{"flavor": terminal + ".shell", "options": opts}}
	}
	for _, tc := range []struct {
		node M
		want string
	}{
		{M{"block": M{}}, "flavor is required"},
		{M{"block": M{"flavor": "org.example.unknown"}}, "block flavor not found"},
		{M{"split": M{"before": leaf("/bin/cat")}}, "after child is required"},
		{terminalNode(M{"size": M{"columns": 2048.0, "rows": 30.0}}), "invalid terminal size"},
		{terminalNode(M{"command": "echo bad"}), "ShellOptions.command"},
		{terminalNode(M{"env": M{"TERM": true}}), "env TERM must be"},
		{terminalNode(M{"env": M{"TERM": []any{"x"}}}), "got an array"},
		{terminalNode(M{"size": M{"columns": 80.0, "rows": 30.0, "cell_width_px": 8.0}}), "provided together"},
	} {
		_, err := f.d.call(f.p, "session.create", M{"initial_windows": []any{first, M{"layout": tc.node}}})
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("expected %q for %#v, got %v", tc.want, tc.node, err)
		}
	}
	f.d.Lock()
	defer f.d.Unlock()
	if len(f.d.Sessions) != 0 || len(f.d.blocks) != 0 {
		t.Fatal("rejected request left a session or block")
	}
}

func TestPublicLayoutNullSplit(t *testing.T) {
	f := setup(t)
	f.p.revision = 41
	node := leaf("/bin/cat")
	node["split"] = nil
	result := f.call("session.create", M{"initial_windows": []any{M{"layout": node}}})
	window := list(result, "initial_windows")[0].(M)
	if ids := list(window, "block_ids"); len(ids) != 1 {
		t.Fatalf("expected a single leaf, got %v", ids)
	}
}
