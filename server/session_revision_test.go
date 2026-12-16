package main

import (
	"encoding/json"
	"testing"
)

func TestSessionViewRevision(t *testing.T) {
	f := setup(t)
	created := f.call("session.create", M{"initial_windows": []M{{"layout": layoutLeaf()}, {"layout": layoutLeaf()}}})
	initial := asMaps(created, "initial_windows")
	if len(initial) != 2 || num(initial[0], "revision", 0) != 1 || num(initial[1], "revision", 0) != 2 {
		t.Fatalf("initial revisions: %v", initial)
	}
	src := f.d.Sessions[0]
	id := src.ID
	f.call("session.attach", M{"session_id": id})
	f.d.Lock()
	f.d.event("terminal.process_changed", M{"session_id": id, "block_id": str(created, "block_id")})
	f.d.Unlock()
	check := func(method string, args M, rev int) M {
		t.Helper()
		args["session_id"] = id
		reply := f.call("session."+method, args)
		if num(reply, "revision", -1) != float64(rev) || src.Revision != rev {
			t.Fatalf("%s reply=%v view=%d want %d", method, reply, src.Revision, rev)
		}
		return reply
	}
	check("focus_window", M{"window_id": src.Active}, 2)
	check("focus_direction", M{"direction": "left"}, 2)
	check("focus_window", M{"window_id": src.Windows[0].ID}, 3)
	check("set_label", M{"label": "main"}, 4)
	check("set_label", M{"label": "main"}, 4)
	dst := str(f.call("session.create", M{}), "session_id")
	first := src.Windows[0].ID
	if _, err := f.d.call(f.p, "session.move_window", M{"session_id": id, "window_id": first, "before_window_id": first}); err == nil || src.Windows[0].ID != first {
		t.Fatal("accepted self reorder or changed the source")
	}
	if reply := f.call("session.move", M{"session_id": id}); len(reply) != 0 || src.Revision != 4 || f.d.Sessions[0].ID != dst {
		t.Fatal("session reorder changed the session view")
	}
	for i := 1; i <= 2; i++ {
		r := check("transfer_window", M{"window_id": src.Windows[0].ID, "to_session_id": dst}, 4+i)
		if num(r, "to_revision", 0) != float64(i) || f.d.session(dst).Revision != i {
			t.Fatalf("destination revision: %v", r)
		}
	}
	if f.d.session(id) != src || len(src.Windows) != 0 {
		t.Fatal("moving the last window destroyed the source session")
	}
	view := obj(f.call("session.attach", M{"session_id": id}), "view")
	if str(view, "session_id") != id || view["active_window_id"] != nil || view["windows"] != nil {
		t.Fatalf("empty session exposed an invalid window: %v", view)
	}
}

func TestPublicCreationRetryDoesNotExposeDesktopIDs(t *testing.T) {
	f := setup(t)
	args := M{"initial_windows": []M{{"layout": layoutLeaf()}}, "idempotency_key": "same"}
	desktop := f.call("session.create", args)
	f.p.revision = 41
	public := f.call("session.create", args)
	if public["window_id"] != nil || public["block_id"] != nil || public["session_id"] != desktop["session_id"] || len(f.d.Sessions) != 1 {
		t.Fatalf("unexpected public retry %v", public)
	}
	creationIDs("session.create", public)
	if public["window_id"] != desktop["window_id"] || public["block_id"] != desktop["block_id"] {
		t.Fatal("CLI shortcuts were lost")
	}
	args["idempotency_key"] = "second"
	second := f.call("session.create", args)
	f.p.gui = true
	private := f.call("session.create", args)
	if private["session_id"] != second["session_id"] || private["block_id"] == nil || second["block_id"] != nil || len(f.d.Sessions) != 2 {
		t.Fatal("retry did not restore desktop view of the receipt")
	}
}

func TestDesktopReceivesOneSnapshotPerLayoutEdit(t *testing.T) {
	f := setup(t)
	f.p.gui = true
	sid := str(f.call("session.create", M{"label": "changes"}), "session_id")
	check := func(label string) {
		t.Helper()
		states := 0
		for len(f.p.out) > 0 {
			var message M
			if err := json.Unmarshal(<-f.p.out, &message); err != nil {
				t.Fatal(err)
			}
			if str(message, "type") == "state" {
				states++
			}
		}
		if states != 1 {
			t.Fatalf("%s sent %d desktop snapshots", label, states)
		}
	}
	check("session")
	leaf := M{"block": M{"flavor": onboarding + ".onboarding"}}
	layout := M{"split": M{"direction": "vertical", "ratio": .5, "before": leaf, "after": leaf}}
	w := f.call("session.new_window", M{"session_id": sid, "layout": layout})
	check("new tab with two panes")
	wid := str(w, "window_id")
	f.call("session.close_window", M{"session_id": sid, "window_id": wid, "undoable_for_secs": 30, "keep_session": false})
	check("close last tab")
	if f.d.session(sid) != nil {
		t.Fatal("desktop close retained the session despite the closing preference")
	}
	f.call("client.undo_close", M{})
	check("reopen")
	if s := f.d.session(sid); s == nil || s.Active != wid || len(s.allBlocks()) != 2 {
		t.Fatal("undo lost the original window or a pane")
	}
}
