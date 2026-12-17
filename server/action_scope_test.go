package main

import (
	"errors"
	"strings"
	"testing"
)

func TestSessionClientDirectoryRequiresAnAttachedSession(t *testing.T) {
	f := setup(t)
	sid := str(f.call("session.create", M{}), "session_id")
	f.p.revision = 41
	check := func(method string, p M, code string) {
		t.Helper()
		_, err := f.d.call(f.p, method, p)
		var problem *requestError
		if !errors.As(err, &problem) || problem.code != code {
			t.Fatalf("%s %v: expected %s, got %v", method, p, code, err)
		}
	}
	const participants = "session.list_clients"
	check(participants, M{"session_id": sid}, "conflict")
	check("client.list", M{"kinds": "app"}, "bad_request")
	f.call("session.attach", M{"session_id": sid})
	for _, key := range []any{nil, "", "invalid", "session:invalid", 42, "session:00000000-0000-0000-0000-000000000000"} {
		check(participants, M{"session_id": key}, "bad_request")
	}
	upper := "session:" + strings.ToUpper(strings.TrimPrefix(sid, "session:"))
	for _, method := range []string{"client.list", participants} {
		rows := asMaps(f.call(method, M{"session_id": upper}), "clients")
		if len(rows) != 1 || rows[0]["client_id"] != f.p.ID {
			t.Fatal(method, rows)
		}
	}
	f.call("session.destroy", M{"session_id": sid})
	check(participants, M{"session_id": sid}, "session_not_found")
	if rows := asMaps(f.call("client.list", M{"session_id": sid}), "clients"); len(rows) != 0 {
		t.Fatal(rows)
	}
}

func TestPaneCallsRespectStreamAttachments(t *testing.T) {
	f := setup(t)
	first := f.call("session.create", M{"layout": leaf("/bin/cat")})
	second := f.call("session.create", M{"layout": leaf("/bin/cat")})
	sid := str(second, "session_id")
	block := str(second, "block_id")
	f.d.Lock()
	f.p.revision = 41
	f.d.Unlock()

	expectConflict := func(method string) {
		t.Helper()
		_, err := f.d.call(f.p, method, M{"session_id": sid, "block_id": block, "method": "process"})
		var problem *requestError
		if !errors.As(err, &problem) || problem.code != "conflict" || problem.status != 409 ||
			problem.message != "stream is not attached to session "+sid {
			t.Fatalf("%s without attachment: %v", method, err)
		}
	}
	expectConflict("block.method")
	f.call("session.attach", M{"session_id": first["session_id"]})
	for _, method := range []string{"session.describe_block", "session.view", "block.close",
		"block.event", "block.method", terminal + ".process", "org.example.counter.add"} {
		expectConflict(method)
	}
	p := M{"session_id": sid, "block_id": block, "method": "process"}
	f.call("session.attach", M{"session_id": sid})
	f.call("block.method", p)
	f.call("session.detach", M{"session_id": sid})
	expectConflict("block.method")
	for _, scope := range []string{"session", "all"} {
		f.call("session.attach_all", M{"event_scope": scope})
		f.call("block.method", p)
		expectConflict("data.connect")
	}
}

func TestAttachedCallsDoNotFallBackToTheActivePane(t *testing.T) {
	f := setup(t)
	current := f.call("session.create", M{"layout": leaf("/bin/cat")})
	sid, bid := str(current, "session_id"), str(current, "block_id")
	f.d.Lock()
	f.p.revision = 41
	f.d.Unlock()
	f.call("session.attach", M{"session_id": sid})

	for _, test := range []struct {
		method string
		args   M
		code   string
	}{
		{"session.view", M{}, "bad_request"},
		{"session.describe_block", M{"block_id": bid}, "bad_request"},
		{"session.describe_block", M{"session_id": sid}, "bad_request"},
		{"session.focus_block", M{"session_id": sid}, "bad_request"},
		{"session.detach_block", M{"session_id": sid}, "bad_request"},
		{"session.set_block_label", M{"session_id": sid, "label": "wrong"}, "bad_request"},
		{"block.method", M{"block_id": bid, "method": "process"}, "session_not_found"},
		{terminal + ".process", M{"session_id": sid}, "bad_request"},
		{"block.event", M{"session_id": sid, "event": M{"type": "focus"}}, "bad_request"},
		{"block.close", M{"block_id": bid}, "session_not_found"},
	} {
		_, err := f.d.call(f.p, test.method, test.args)
		var failure *requestError
		if !errors.As(err, &failure) || failure.code != test.code {
			t.Fatalf("%s %v: expected %s, got %v", test.method, test.args, test.code, err)
		}
	}

	upper := func(id string) string {
		kind, value, _ := strings.Cut(id, ":")
		return kind + ":" + strings.ToUpper(value)
	}
	args := M{"session_id": upper(sid), "block_id": upper(bid)}
	block := obj(f.call("session.describe_block", args), "block")
	if block["block_id"] != bid || block["placement"] != "placed" || block["label"] == "wrong" {
		t.Fatal(block)
	}
}
