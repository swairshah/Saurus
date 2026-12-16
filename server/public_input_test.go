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

func TestDesktopReadsOnlyPipelineBoundedCaptures(t *testing.T) {
	area := M{"from": M{"tag": "screen", "y": 20}, "to": M{"tag": "screen", "y": 70}}
	capture := func(args M) M {
		return M{"block_id": "block:demo", "method": "format", "args": args}
	}
	if !desktopRead(M{"method": "size"}) || !desktopRead(capture(M{
		"format": "vt", "max_bytes": float64(512 << 10), "area": area,
	})) {
		t.Fatal("viewport reads would stall input")
	}
	for _, p := range []M{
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
