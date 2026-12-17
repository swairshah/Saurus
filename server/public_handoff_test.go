package main

import (
	"bytes"
	"encoding/base64"
	"errors"
	"io"
	"net"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestReopenDisplay(t *testing.T) {
	for _, tc := range []struct {
		err   error
		retry bool
	}{
		{&websocket.CloseError{Code: websocket.CloseAbnormalClosure}, true},
		{&websocket.CloseError{Code: websocket.CloseTryAgainLater, Text: reconnectTerminal}, true},
		{&net.OpError{Op: "read", Err: errors.New("reset")}, true},
		{io.ErrUnexpectedEOF, true},
		{errLaunchGrid, true},
		{&websocket.CloseError{Code: 4000, Text: "block closed"}, false},
		{&websocket.CloseError{Code: websocket.CloseGoingAway}, false},
		{&websocket.CloseError{Code: websocket.CloseNormalClosure}, false},
		{&websocket.CloseError{Code: websocket.ClosePolicyViolation}, false},
		{&websocket.CloseError{Code: websocket.CloseTryAgainLater, Text: "unavailable"}, false},
		{errors.New("invalid snapshot"), false},
		{io.EOF, false},
	} {
		stream := &terminalStream{}
		if stream.canReopen(tc.err) != tc.retry {
			t.Errorf("retry %q, want %t", tc.err, tc.retry)
		}
		stream.awaitingReplay = true
		if stream.canReopen(tc.err) {
			t.Errorf("retried twice on %q", tc.err)
		}
	}
}

func TestGridHandoff(t *testing.T) {
	for _, tc := range []struct {
		screen, owner   string
		reject, replace bool
		marker          string
	}{
		{"primary", "other", false, false, ""},
		{"alternate", "me", false, false, ""},
		{"alternate", "other", false, true, ""},
		{"alternate", "other", true, true, ""},
		{"alternate", "other", false, false, "applied"},
		{"alternate", "other", false, false, "during-probe"},
		{"alternate", "other", false, true, "unusable"},
		{"alternate", "other", false, true, "missing"},
		{"alternate", "other", true, false, "denied"},
	} {
		name := tc.screen + "-" + tc.owner
		if tc.reject {
			name += "-rejected"
		}
		if tc.marker != "" {
			name += "-" + tc.marker
		}
		t.Run(name, func(t *testing.T) {
			control, peer := testSocketPair(t, "rex.control.v1")
			r := publicConnection(control, "")
			old, _ := testSocketPair(t, dataProtocol)
			next, data := testSocketPair(t, dataProtocol)
			dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
			dial.ready <- next
			h := &gridHandoff{
				clientID: "me", old: &terminalStream{c: old}, retiring: make(chan struct{}),
				next: terminalOpen{sid: "s", bid: "b", mode: "take", dial: dial},
			}
			source := &gridCandidate{owner: tc.owner, applied: make(chan bool, 1)}
			h.size = terminalSizeRequest{cols: 167, rows: 48, width: 14, height: 28}
			h.old.size = h.size
			if tc.marker != "" {
				h.old.candidate.Store(source)
			}
			done := make(chan struct{})
			go h.run(r, done)
			read := func(method string) M {
				t.Helper()
				var req M
				if err := peer.ReadJSON(&req); err != nil || req["method"] != method {
					t.Fatalf("expected %s, got %v (%v)", method, req, err)
				}
				return req
			}
			reply := func(req, payload M) {
				t.Helper()
				response := M{"type": "response", "id": req["id"], "payload": payload}
				if payload == nil {
					response["error"] = M{"message": "closed"}
				}
				if err := peer.WriteJSON(response); err != nil {
					t.Fatal(err)
				}
			}
			screen, size := read("block.method"), read("block.method")
			if obj(screen, "payload")["method"] != "modes" || obj(size, "payload")["method"] != "size" {
				t.Fatal("missing screen or ownership probe")
			}
			reply(size, M{"owner": tc.owner, "columns": 178, "rows": 48})
			id, err := r.sendControl("desktop:", "block.method", M{"method": "write"})
			if err != nil {
				t.Fatal(err)
			}
			reply(read("block.method"), M{"bytes_written": 1})
			select {
			case ack := <-r.desktop:
				if ack["id"] != id || h.retired() {
					t.Fatal("early retire or misrouted input")
				}
			case <-time.After(2 * time.Second):
				t.Fatal("input was blocked by the unanswered modes probe")
			}
			if tc.marker == "during-probe" {
				// An earlier explicit tab claim reached the display before
				// the modes reply, after size had reported the old owner.
				h.old.aligned.Store(true)
				cache := replayCache{stream: h.old}
				cache.resolve(true)
			}
			reply(screen, M{"screen": tc.screen})
			if tc.marker != "" {
				claim := read("session.own_block")
				if h.retired() || obj(claim, "payload")["mode"] != "take" {
					t.Fatal("original stream must remain open during takeover")
				}
				if tc.marker == "denied" {
					reply(claim, nil)
				} else {
					reply(claim, M{})
					if tc.marker != "missing" && tc.marker != "during-probe" {
						source.applied <- tc.marker == "applied"
					}
				}
			}
			if tc.replace {
				ticket := read("data.connect")
				if !h.retired() {
					t.Fatal("wrong replacement order")
				}
				if tc.marker == "" {
					claim := read("session.own_block")
					if obj(claim, "payload")["mode"] != "take" {
						t.Fatal("missing takeover")
					}
					reply(claim, M{})
				}
				if tc.reject {
					reply(ticket, nil)
				} else {
					raw := bytes.Repeat([]byte{7}, 16)
					reply(ticket, M{"ticket": base64.RawURLEncoding.EncodeToString(raw)})
					if _, key, err := data.ReadMessage(); err != nil || !bytes.Equal(key, append([]byte{1}, raw...)) {
						t.Fatalf("ticket %x, %v", key, err)
					}
					welcome := make([]byte, 32)
					welcome[0], welcome[24] = 0x81, 1
					if err := data.WriteMessage(websocket.BinaryMessage, welcome); err != nil {
						t.Fatal(err)
					}
				}
			}
			select {
			case <-done:
				if h.retired() != tc.replace || (h.next.err != nil) != tc.reject ||
					(h.next.stream != nil) != (tc.replace && !tc.reject) {
					t.Fatalf("retired %v, stream %v, error %v", h.retired(), h.next.stream, h.next.err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("handoff did not finish")
			}
		})
	}
}

// All three focus requests must arrive before the first reply goes out.
// Only a recent affirmative answer for this particular stream can replace
// the ownership check when the selection reaches the view.
func TestFocusExistingGrid(t *testing.T) {
	for _, scenario := range []string{"current", "expired", "replaced", "primary", "local tab"} {
		t.Run(scenario, func(t *testing.T) {
			control, peer := testSocketPair(t, "rex.control.v1")
			sid, bid := "session:test", "block:test"
			s := &terminalStream{sid: sid}
			source := &gridCandidate{owner: "other", applied: make(chan bool, 1)}
			s.candidate.Store(source)
			d := &publicDesktop{publicClient: publicConnection(control, ""), clientID: "me", streams: map[string]*terminalStream{bid: s}, sizes: map[string]terminalSizeRequest{bid: {cols: 60, rows: 20}}}
			d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{M{"block_id": bid}}}}}}}
			read := func(method string) M {
				t.Helper()
				var req M
				if err := peer.ReadJSON(&req); err != nil || str(req, "method") != method {
					t.Fatalf("expected %s, got %v (%v)", method, req, err)
				}
				return req
			}
			answer := func(req, payload M) {
				t.Helper()
				if err := peer.WriteJSON(M{"type": "response", "id": req["id"], "payload": payload}); err != nil {
					t.Fatal(err)
				}
			}
			result := make(chan error, 1)
			changeFocus := scenario != "local tab"
			go func() {
				f, err := d.prepareTab(M{"block_id": bid}, changeFocus)
				if err == nil && f != nil {
					if err = d.receiveBatch(f.pending, time.Second); err == nil {
						_, err = d.finishFocus(f)
					}
				}
				result <- err
			}()
			if changeFocus {
				focus := read("session.focus_block")
				modes, size := read("block.method"), read("block.method")
				screen := "alternate"
				if scenario == "primary" {
					screen = "primary"
				}
				answer(size, M{"owner": "other"})
				answer(modes, M{"screen": screen})
				answer(focus, M{})
			}
			select {
			case err := <-result:
				if err != nil {
					t.Fatal(err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("tab preparation blocked the input queue")
			}
			if scenario == "expired" {
				d.preparedAt = time.Now().Add(-time.Second)
			}
			if scenario == "replaced" {
				s.candidate.Store(&gridCandidate{owner: "third", applied: make(chan bool, 1)})
			}
			h, mounting, err := d.watch(M{"blocks": []any{bid}, "interactive": bid})
			if err != nil || h == nil || mounting != nil || d.probedGrid != nil {
				t.Fatalf("watch %v %v", h, err)
			}
			done := make(chan struct{})
			go h.run(d.publicClient, done)
			if !changeFocus {
				modes, size := read("block.method"), read("block.method")
				answer(size, M{"owner": "other"})
				answer(modes, M{"screen": "alternate"})
			}
			if scenario == "current" || !changeFocus {
				answer(read("session.own_block"), M{})
				source.applied <- true
			} else {
				modes, size := read("block.method"), read("block.method")
				answer(size, M{"owner": "me"})
				answer(modes, M{"screen": "primary"})
			}
			select {
			case <-done:
				if h.next.err != nil || h.retired() {
					t.Fatal("original stream replaced", h.next.err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("unexpected extra probe")
			}
		})
	}
}

func TestPaneNavigationOnLocalTab(t *testing.T) {
	control, peer := testSocketPair(t, "rex.control.v1")
	client := publicConnection(control, "")
	sid, a, b := "session:test", "block:left", "block:right"
	left, right := M{"block_id": a}, M{"block_id": b}
	layer := M{"blocks": []any{left, right}, "layout": M{"split": M{"direction": "horizontal", "before": left, "after": right}}}
	client.attached[sid] = true
	client.views[sid] = M{"active_window_id": "other", "windows": []any{
		M{"window_id": "other", "focused_block_id": "block:other"},
		M{"window_id": "here", "focused_block_id": a, "layers": []any{layer}},
	}}
	for _, method := range []string{"session.focus_next_pane", "session.focus_previous_pane", "session.focus_direction"} {
		done := make(chan error, 1)
		go func() {
			_, err := client.request(method, M{"block_id": a, "direction": "right", "wrap": true})
			done <- err
		}()
		var req M
		if err := peer.ReadJSON(&req); err != nil {
			t.Fatal(err)
		}
		args := obj(req, "payload")
		if req["method"] != "session.focus_block" || args["block_id"] != b || args["session_id"] != sid {
			t.Fatalf("%s sent %v", method, req)
		}
		if err := peer.WriteJSON(M{"type": "response", "id": req["id"], "payload": M{}}); err != nil {
			t.Fatal(err)
		}
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
}

func TestHandoffRequiresConsistentGrid(t *testing.T) {
	size := terminalSizeRequest{cols: 90, rows: 33}
	h := gridHandoff{old: &terminalStream{size: size}, size: size, clientID: "mine"}
	request := M{"client_id": "mine", "columns": 90.0, "rows": 33.0}
	current := M{"columns": 90.0, "rows": 33.0, "desired": []any{request}}
	if h.aligned(current) {
		t.Fatal("trusted a stream before its resize marker")
	}
	h.old.aligned.Store(true)
	if !h.aligned(current) {
		t.Fatal("missed matching viewport")
	}
	current["columns"] = 80.0
	if h.aligned(current) {
		t.Fatal("ignored the server grid")
	}
	current["columns"] = 90.0
	request["rows"] = 44.0
	if h.aligned(current) {
		t.Fatal("ignored a pending resize")
	}
	request["rows"] = 33.0
	h.size.cols++
	if h.aligned(current) {
		t.Fatal("ignored the local viewport")
	}
	h.size = size
	request["client_id"] = "other"
	if h.aligned(current) {
		t.Fatal("accepted another viewer's request")
	}
}
