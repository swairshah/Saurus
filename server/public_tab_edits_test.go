package main

import (
	"maps"
	"testing"
)

func TestQueueOnlyCompatibleTabMoves(t *testing.T) {
	d := &publicDesktop{publicClient: &publicClient{
		views: map[string]M{
			"s":   {"windows": []any{M{"window_id": "a"}, M{"window_id": "b"}, M{"window_id": "c"}}},
			"dst": {"windows": []any{M{"window_id": "d"}, M{"window_id": "e"}}},
		},
		attached: map[string]bool{"s": true, "dst": true},
	}}
	for _, method := range []string{"session.move_window", "session.transfer_window"} {
		t.Run(method, func(t *testing.T) {
			transfer := method == "session.transfer_window"
			first := M{"window_id": "a", "session_id": "s", "before_window_id": "c"}
			if transfer {
				first["to_session_id"], first["before_window_id"], first["focus"] = "dst", "d", true
			}
			edit, args := d.queuedTabEdit(method, first, nil)
			if edit == nil || !maps.Equal(args, first) || edit.focus != transfer || edit.destination != str(first, "to_session_id") {
				t.Fatal("missing or incorrect initial move", edit, args)
			}
			pending := map[string]pendingWrite{"1": {tab: edit}}
			next := maps.Clone(first)
			next["window_id"] = "b"
			if transfer {
				next["focus"] = false
			}
			if _, args := d.queuedTabEdit(method, next, pending); !maps.Equal(args, next) {
				t.Fatal("lost anchor or focus flag", args)
			}
			for _, patch := range []M{
				{"window_id": "a"}, {"window_id": "gone"}, {"session_id": ""}, {"window_id": ""},
				{"session_id": "dst"}, {"index": 0}, {"before_window_id": "b"},
				{"before_window_id": ""}, {"before_window_id": "e"}, {"block_id": "pane"},
			} {
				p := maps.Clone(next)
				maps.Copy(p, patch)
				if edit, _ := d.queuedTabEdit(method, p, pending); edit != nil {
					t.Fatal("passed incompatible move", p)
				}
			}
			if transfer {
				for _, patch := range []M{{"focus": true}, {"to_session_id": "s"}, {"to_session_id": "gone"}, {"before_window_id": "c"}} {
					p := maps.Clone(next)
					maps.Copy(p, patch)
					if edit, _ := d.queuedTabEdit(method, p, pending); edit != nil {
						t.Fatal("passed incompatible transfer", p)
					}
				}
			}
			delete(next, "before_window_id")
			if edit, _ := d.queuedTabEdit(method, next, pending); edit != nil {
				t.Fatal("append passed a pending insertion")
			}
			if edit, args := d.queuedTabEdit(method, next, nil); edit == nil || !maps.Equal(args, next) {
				t.Fatal("failed to append", args)
			}
			for _, barrier := range []pendingWrite{{ordered: true}, {tab: &tabEdit{method: "session.close_window", source: "s", window: "a"}}} {
				if edit, _ := d.queuedTabEdit(method, next, map[string]pendingWrite{"other": barrier}); edit != nil {
					t.Fatal("passed outstanding operation")
				}
			}
			if canPassWrites("block.method", nil, true, pending) || canDispatchSelection(pending) || canPassDivider("x", pending) {
				t.Fatal("input or focus passed a move")
			}
			key := "s"
			if transfer {
				key = "dst"
			}
			d.attached[key] = false
			defer func() { d.attached[key] = true }()
			if edit, _ := d.queuedTabEdit(method, next, nil); edit != nil {
				t.Fatal("unattached move")
			}
		})
	}
}
