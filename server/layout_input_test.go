package main

import (
	"strings"
	"testing"

	"github.com/creack/pty"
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
		{terminalNode(M{"theme": M{"palette": []string{"257=abcdef"}}}), "palette index"},
		{terminalNode(M{"theme": M{"background": "1234"}}), "background color"},
		{terminalNode(M{"theme": true}), "term.DefaultColors"},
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

func TestPublicLaunchMeasurement(t *testing.T) {
	f := setup(t)
	f.p.revision = 41
	node := leaf("/bin/cat")
	grid := M{"columns": 93, "rows": 34, "cell_width_px": 11, "cell_height_px": 23}
	obj(obj(node, "block"), "options")["size"] = grid
	created := f.call("session.create", M{"initial_windows": []any{M{"layout": node}}})
	sid := str(created, "session_id")
	f.call("session.attach", M{"session_id": sid})
	window := list(created, "initial_windows")[0].(M)
	size := f.call(terminal+".size", M{"session_id": sid, "block_id": list(window, "block_ids")[0]})
	for key, n := range grid {
		if num(size, key, 0) != float64(n.(int)) {
			t.Fatalf("expected launch grid %v, got %v", grid, size)
		}
	}
	desired := list(size, "desired")
	if size["owner"] != nil || len(desired) != 1 || desired[0].(M)["client_id"] != f.p.ID {
		t.Fatalf("launch size should be remembered without claiming ownership: %v", size)
	}
}

func TestProgramSeesPixelDimensionsAtLaunchAndAfterZoom(t *testing.T) {
	f := setup(t)
	f.p.revision = 41
	node := leaf("/bin/cat")
	obj(obj(node, "block"), "options")["size"] = M{
		"columns": 96, "rows": 25, "cell_width_px": 14, "cell_height_px": 28,
	}
	created := f.call("session.create", M{"initial_windows": []any{M{"layout": node}}})
	sid := str(created, "session_id")
	bid := firstBlock(list(created, "initial_windows")[0].(M))
	check := func(cols, rows, width, height uint16) {
		t.Helper()
		f.d.Lock()
		defer f.d.Unlock()
		size, err := pty.GetsizeFull(f.d.blocks[bid].pty)
		if err != nil || size.Cols != cols || size.Rows != rows || size.X != width || size.Y != height {
			t.Fatalf("unexpected PTY dimensions: %+v (%v)", size, err)
		}
	}
	check(96, 25, 1344, 700)
	f.call("session.attach", M{"session_id": sid})
	resize := func(cols, rows, width, height int) {
		f.call(terminal+".resize", M{"session_id": sid, "block_id": bid, "args": M{
			"columns": cols, "rows": rows, "cell_width_px": width, "cell_height_px": height,
		}})
	}
	resize(96, 25, 12, 24)
	check(96, 25, 1152, 600)
	resize(96, 25, 800, 3000)
	check(96, 25, 65535, 65535)
	resize(95, 24, 8, 16)
	check(95, 24, 760, 384)
}
