package main

import (
	"encoding/json"
	"reflect"
	"testing"
)

func TestDesktopSessionReferences(t *testing.T) {
	decode := func(message M) M {
		var v M
		if err := json.Unmarshal(encoded(message), &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	a := &Session{ID: "a", Label: "A"}
	b := &Session{ID: "b", Label: "B"}
	state := State{Sessions: []*Session{a, b}, Active: "b", Hosts: []M{{"label": "studio"}}, HostID: "local"}
	block := &Block{ID: "block", Session: a.ID, Title: "first"}
	a.Detached = []*Block{block}
	config := M{"actions": M{"example": M{"title": "Old"}}}
	message := M{"type": "state", "state": state, "config": config, "config_error": "", "terminal_notifications": true}
	var left, right desktopSubscription
	f := newDesktopFrame(message)
	first := decode(left.next(f, "b"))
	if num(first, "state_revision", 0) != 1 || first["state_base"] != nil {
		t.Fatal(first)
	}
	delete(first, "state_revision")
	if !reflect.DeepEqual(first, decode(message)) {
		t.Fatalf("initial state differs: %v", first)
	}
	// The same frame may be sent to another window with a different
	// active session and a different subscription history.
	second := decode(right.next(f, "a"))
	if str(obj(second, "state"), "active_session_id") != "a" || len(asMaps(obj(second, "state"), "sessions")) != 2 {
		t.Fatal(second)
	}
	block.Title = "second" // no session revision change
	state.Sessions = []*Session{b, a}
	message["state"] = state
	f = newDesktopFrame(message)
	reply := decode(left.next(f, "a"))
	rows := list(obj(reply, "state"), "sessions")
	if num(reply, "state_base", 0) != 1 || num(reply, "state_revision", 0) != 2 || reply["config"] != nil ||
		len(rows) != 2 || rows[0] != "b" || !reflect.DeepEqual(rows[1], decode(M{"row": a})["row"]) {
		t.Fatal(reply)
	}
	if num(decode(right.next(f, "b")), "state_base", 0) != 1 {
		t.Fatal("subscriptions shared a sequence")
	}
	state.Sessions = []*Session{a}
	message["state"] = state
	message["config_error"] = "parse error"
	reply = decode(left.next(newDesktopFrame(message), "a"))
	if !reflect.DeepEqual(list(obj(reply, "state"), "sessions"), []any{"a"}) || str(reply, "config_error") != "parse error" {
		t.Fatal(reply)
	}
	obj(obj(config, "actions"), "example")["title"] = "New"
	state.Sessions = []*Session{a, b}
	message["state"] = state
	reply = decode(left.next(newDesktopFrame(message), "b"))
	if !reflect.DeepEqual(reply["config"], decode(config)) || len(asMaps(obj(reply, "state"), "sessions")) != 1 {
		t.Fatalf("undo or config reload missed: %v", reply)
	}
}

func TestPublicDesktopSessionReferences(t *testing.T) {
	var delivery desktopSubscription
	view := M{"session_id": "s", "label": "work"}
	state := M{"sessions": []M{view}, "active_session_id": "s", "hosts": []M{}}
	message := M{"type": "state", "state": state, "config": M{}, "public_bridge": true}
	delivery.next(newDesktopFrame(message), "")
	message["successful_exits"] = []string{"old"}
	reply := delivery.next(newDesktopFrame(message), "")
	if !reflect.DeepEqual(list(obj(reply, "state"), "sessions"), []any{"s"}) ||
		!flag(reply, "public_bridge", false) || !reflect.DeepEqual(reply["successful_exits"], message["successful_exits"]) ||
		str(obj(reply, "state"), "active_session_id") != "s" {
		t.Fatal(reply)
	}
	view["label"] = "renamed"
	reply = delivery.next(newDesktopFrame(message), "")
	if id, ok := list(obj(reply, "state"), "sessions")[0].(string); ok {
		t.Fatalf("cached mutated session %q", id)
	}
}
