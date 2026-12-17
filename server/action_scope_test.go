package main

import (
	"errors"
	"testing"
)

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
