package main

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestCoalesceQueuedTerminalWrites(t *testing.T) {
	request := func(id, bid, text string) M {
		return M{"id": id, "method": "block.method", "payload": M{"method": "write", "block_id": bid, "args": M{"data": text}}}
	}
	first := request("first", "a", "π")
	next := request("second", "a", "")
	obj(next, "payload")["args"] = M{"base64": "55WM"}
	for _, barrier := range []M{request("other", "b", "x"), {"method": "saurus.watch"}, {"method": "block.method", "payload": M{"method": "resize", "block_id": "a"}}} {
		queue := make(chan M, 4)
		held := make(chan M, 1)
		queue <- next
		queue <- barrier
		queue <- request("after", "a", "y")
		args, _ := blockParameters("s", "a", obj(first, "payload"))
		receipts := collectWrites(first, args, queue, held)
		if str(obj(args, "args"), "data") != "π界" || len(receipts) != 2 || len(held) != 1 || len(queue) != 1 || !bytes.Equal(encoded(<-held), encoded(barrier)) {
			t.Fatal(args, receipts)
		}
		var out bytes.Buffer
		if err := acknowledgeWrites(json.NewEncoder(&out), M{"payload": M{"bytes_written": float64(5)}}, receipts); err != nil {
			t.Fatal(err)
		}
		dec := json.NewDecoder(&out)
		for _, want := range []writeReceipt{{"first", 2}, {"second", 3}} {
			var reply M
			if dec.Decode(&reply) != nil || reply["id"] != want.id || int(num(obj(reply, "payload"), "bytes_written", 0)) != want.bytes {
				t.Fatal(reply)
			}
		}
	}
}

func TestDesktopReadsOnlyPipelineBoundedQueries(t *testing.T) {
	area := M{"from": M{"tag": "screen", "y": 20}, "to": M{"tag": "screen", "y": 70}}
	capture := func(args M) M {
		return M{"block_id": "block:demo", "method": "format", "args": args}
	}
	list := func(limit float64) M {
		return M{"block_id": "block:demo", "method": "list_dir", "args": M{"limit": limit}}
	}
	page := func(id, offset, limit float64) M {
		return M{"block_id": "block:demo", "method": "blob_read", "args": M{"id": id, "offset": offset, "max_bytes": limit}}
	}
	if !desktopRead(M{"method": "size"}) || !desktopRead(page(1, 0, 512<<10)) || !desktopRead(list(2000)) || !desktopRead(capture(M{
		"format": "vt", "max_bytes": float64(512 << 10), "area": area,
	})) {
		t.Fatal("viewport reads would stall input")
	}
	for _, p := range []M{
		list(0), list(-1), list(2001), {"method": "list_dir", "args": M{"limit": 500.0}},
		page(0, 1, 1024), page(1, -1, 1024), page(1, 0, 0), page(1, 1, 1<<20),
		capture(M{"format": "vt", "area": area}),
		capture(M{"format": "vt", "max_bytes": float64(1024)}),
		capture(M{"format": "vt", "max_bytes": float64(1 << 20), "area": area}),
		capture(M{"format": "text", "max_bytes": float64(1024), "area": area}),
		{"method": "write"}, {"method": "resize"}, {"method": "set_theme"}, {"method": "input"},
	} {
		if desktopRead(p) {
			t.Fatalf("treated ordered request as an independent viewport read: %v", p)
		}
	}
}

func TestLaunchSiblingOrdering(t *testing.T) {
	writes := map[string]pendingWrite{"resize": {launch: "new"}}
	watch := M{"blocks": []any{"new"}, "sizes": M{"new": M{"cols": 87.0, "rows": 31.0}}}
	for _, tc := range []struct {
		method        string
		p             M
		ordered, pass bool
	}{
		{"saurus.watch", watch, false, true},
		{"saurus.watch", M{"blocks": []any{"old"}, "sizes": watch["sizes"]}, false, false},
		{"saurus.watch", M{"sizes": M{"old": M{}}}, false, false},
		{"block.method", M{"block_id": "new", "method": "set_theme"}, false, true},
		{"block.method", M{"block_id": "new", "method": "write"}, true, true},
		{"block.method", M{"block_id": "old", "method": "write"}, true, false},
		{"block.method", M{"block_id": "new", "method": "write"}, false, false},
		{"block.method", M{"block_id": "new", "method": "resize"}, false, false},
		{"session.close", M{}, false, false},
	} {
		if canPassWrites(tc.method, tc.p, tc.ordered, writes) != tc.pass {
			t.Errorf("unexpected write barrier for %s %v (ordered=%v)", tc.method, tc.p, tc.ordered)
		}
	}
	writes["key"] = pendingWrite{ordered: true}
	if canPassWrites("saurus.watch", watch, false, writes) {
		t.Fatal("watch bypassed an outstanding keystroke")
	}
}

func TestOrderedTerminalResizes(t *testing.T) {
	d := &publicDesktop{streams: map[string]*terminalStream{"pane": {sid: "s"}}}
	resize := M{"block_id": "pane", "method": "resize"}
	write := M{"block_id": "pane", "method": "write"}
	var actions []any
	for _, name := range []string{"write", "resize"} {
		actions = append(actions, M{"kind": "block", "name": terminal + "." + name})
	}
	for _, tc := range []struct {
		catalog         []any
		writes, resizes bool
	}{
		{actions, true, true},
		{actions[:1], true, false},
		{actions[1:], false, false},
		{append(actions[:1:1], M{"kind": "lua", "name": terminal + ".resize"}), true, false},
		{nil, false, false},
	} {
		d.readActions(M{"actions": tc.catalog})
		if d.orderedInput(write, "s") != tc.writes || d.orderedInput(resize, "s") != tc.resizes {
			t.Fatalf("wrong queue after catalog update: %v", tc.catalog)
		}
		for _, p := range []M{
			{"block_id": "plugin", "method": "resize"},
			{"block_id": "pane", "method": "resize", "session_id": "other"},
			{"block_id": "pane", "method": "input"},
		} {
			if d.orderedInput(p, "s") {
				t.Fatal("ordered action for wrong target or method", p)
			}
		}
	}
}

func TestOrderedTerminalInputParts(t *testing.T) {
	d := &publicDesktop{}
	input := M{"method": "input", "block_id": "b", "session_id": "s"}
	write := M{"kind": "block", "name": terminal + ".write"}
	parts := M{"kind": "block", "name": terminal + ".input"}
	for _, tc := range []struct {
		catalog []any
		ordered bool
	}{
		{[]any{parts}, false},
		{[]any{write, parts}, true},
		{[]any{write}, false},
		{[]any{write, M{"kind": "lua", "name": terminal + ".input"}}, false},
	} {
		d.readActions(M{"actions": tc.catalog})
		if d.orderedInput(input, "s") != tc.ordered || d.orderedInput(input, "other") ||
			d.orderedInput(input, "") || d.orderedInput(M{"method": "input"}, "s") {
			t.Fatalf("incorrect input queue after catalog update: %v", tc.catalog)
		}
	}
}

func TestIndependentDividerWrites(t *testing.T) {
	views := map[string]M{"work": {"windows": []any{M{"layers": []any{M{
		"blocks": []any{M{"block_id": "a"}, M{"block_id": "b"}, M{"block_id": "c"}},
		"layout": M{"split": M{"split_id": "outer", "direction": "horizontal",
			"before": M{"block_id": "a"}, "after": M{"split": M{"split_id": "inner",
				"direction": "vertical", "before": M{"block_id": "b"}, "after": M{"block_id": "c"}}}}},
	}}}}}}
	move := M{"block_id": "a", "split_id": "inner", "ratio": 0.63}
	got := liveDivider(views, "work", move)
	if str(got, "session_id") != "work" || str(got, "direction") != "vertical" ||
		str(got, "before_block_id") != "b" || str(got, "after_block_id") != "c" || got["ratio"] != 0.63 {
		t.Fatal("misaddressed divider", got)
	}
	for _, incompatible := range []M{
		{"session_id": "elsewhere"}, {"block_id": "gone"}, {"split_id": "closed"},
		{"delta": .2}, {"ratio": nil}, {"before_block_id": "b"},
	} {
		p := fields(move, "block_id split_id ratio")
		for k, v := range incompatible {
			p[k] = v
		}
		if liveDivider(views, "work", p) != nil {
			t.Fatalf("unsafe divider request %v", p)
		}
	}
	writes := map[string]pendingWrite{"key": {ordered: true}, "split": {divider: "outer"}}
	if !canPassDivider("inner", writes) || canPassDivider("outer", writes) ||
		!canPassWrites("block.method", M{"method": "resize"}, true, writes) ||
		canPassWrites("session.move_block", M{}, false, writes) {
		t.Fatal("incorrect ordering for independent divider, grid or layout changes")
	}
	for _, barrier := range []pendingWrite{{launch: "new", ordered: true}, {}} {
		writes["wait"] = barrier
		if canPassDivider("inner", writes) {
			t.Fatal("bypassed a launch or unordered input")
		}
	}
}

func TestLiveSplitSelection(t *testing.T) {
	d := &publicDesktop{
		streams:        map[string]*terminalStream{"left": {sid: "s"}, "right": {sid: "s"}, "hidden": {sid: "t"}},
		background:     backgroundPanes{"hidden": {session: "t"}},
		watched:        map[string]bool{"left": true, "right": true, "hidden": true},
		previewSession: "s",
	}
	watch := M{"blocks": []any{"right", "hidden", "left"}, "interactive": "left", "prefetch_session_id": "s"}
	if !d.liveSelection("saurus.watch", watch, nil) || !d.liveSelection("session.focus_block", M{"block_id": "right"}, nil) {
		t.Fatal("existing split would stall input")
	}
	resume := &mountBatch{session: "s", restoring: []*terminalOpen{{sid: "s", bid: "left"}}}
	returning := &publicDesktop{watched: d.watched, background: d.background}
	if !returning.liveSelection("saurus.watch", watch, resume) || returning.liveSelection("saurus.watch", watch, nil) {
		t.Fatal("only the restoring pane should allow early activation")
	}
	for _, other := range []*mountBatch{
		{session: "s", restoring: []*terminalOpen{{sid: "t", bid: "left"}}},
		{session: "t", restoring: resume.restoring},
		{session: "s", restoring: []*terminalOpen{{sid: "s", bid: "right"}}},
	} {
		if returning.liveSelection("saurus.watch", watch, other) {
			t.Fatal("accepted unrelated mount")
		}
	}
	for _, override := range []M{
		{"blocks": []any{"left", "right"}}, {"blocks": []any{"left", "left", "right"}},
		{"blocks": []any{"left", "new", "right"}}, {"interactive": "hidden"},
		{"sizes": M{"right": M{"cols": 80}}}, {"prefetch_session_id": "t"}, {"interactive": ""},
	} {
		p := fields(watch, "blocks interactive prefetch_session_id")
		for k, v := range override {
			p[k] = v
		}
		if d.liveSelection("saurus.watch", p, nil) || returning.liveSelection("saurus.watch", p, resume) {
			t.Fatalf("treated %v as a reactivation", p)
		}
	}
	for _, p := range []M{{"block_id": "absent"}, {"block_id": "left", "session_id": "t"}, {"block_id": "hidden"}, {}} {
		if d.liveSelection("session.focus_block", p, nil) {
			t.Fatal(p)
		}
	}
	writes := map[string]pendingWrite{"key": {typing: true, ordered: true}}
	if !canDispatchSelection(writes) {
		t.Fatal("typing blocked focus")
	}
	for _, w := range []pendingWrite{{ordered: true}, {divider: "split"}, {launch: "new"}, {}} {
		writes["pending"] = w
		if canDispatchSelection(writes) {
			t.Fatal("bypassed a write barrier")
		}
	}
}
