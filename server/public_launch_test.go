package main

import (
	"bytes"
	"encoding/base64"
	"errors"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// Hold every reply until the desktop has asked for the layout and the
// new terminal's metadata and ticket. A successful ticket must never
// publish a pane the authoritative view no longer contains.
func TestDesktopLaunchRoundTrips(t *testing.T) {
	for _, tc := range []struct {
		method       string
		gone, legacy bool
	}{
		{method: "session.new_window"},
		{method: "session.new_split"},
		{method: "session.new_layer"},
		{method: "session.create"},
		{method: "session.new_window", gone: true},
		{method: "session.create", gone: true},
		{method: "session.create", legacy: true},
		{method: "session.create", legacy: true, gone: true},
	} {
		name := tc.method
		if tc.legacy {
			name += "/legacy"
		}
		if tc.gone {
			name += "/already_closed"
		}
		t.Run(name, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, ""), details: map[string]M{}}
			sid, bid := id("session"), id("block")
			d.legacyBoot = tc.legacy
			d.active = sid
			d.prepared, d.preparedAt = bid, time.Now()
			d.upgrade = &terminalDial{cancel: func() {}}
			params := M{"layout": M{"block": M{"flavor": terminal + ".shell", "options": M{"cwd": "/lab"}}}}
			result := M{"block_id": bid}
			isSession := tc.method == "session.create"
			if isSession {
				result["session_id"] = sid
				params = M{"initial_windows": []any{params}}
				d.refreshList = true
			} else {
				d.sessions = []string{sid}
				d.attached[sid] = true
				d.views[sid] = M{"session_id": sid}
				d.revisions[sid] = true
			}
			d.rememberLaunch(params, result, launchOptions(tc.method, params))
			done := make(chan error, 1)
			go func() {
				_, err := d.snapshot(false, nil)
				done <- err
			}()
			var blocks []any
			if !tc.gone {
				blocks = append(blocks, M{"block_id": bid, "creator_name": terminal})
			}
			layer := M{"blocks": blocks}
			view := M{"session_id": sid, "windows": []any{M{"layers": []any{layer}}}}
			results := map[string]M{
				"process":        {"child": M{"name": "zsh"}},
				"title":          {"title": "prompt"},
				"program_status": {"records": []any{M{"state": "working"}}},
				"data.connect":   {"ticket": "launch"},
			}
			if isSession {
				sessions := []any{}
				if !tc.gone {
					sessions = append(sessions, M{"session_id": sid})
				}
				delete(results, "data.connect")
				results["session.bootstrap"] = M{
					"attach_all": M{"sessions": sessions}, "client_id": "client:launch",
					"attached_sessions": []M{{"session": M{"session_id": sid}, "view": view}},
					"data_tickets": []M{{"session_id": sid, "block_id": bid, "ticket": "launch",
						"subprotocol": dataProtocol, "data_ref_id": "terminal"}},
				}
				if tc.legacy {
					delete(results, "session.bootstrap")
					results["session.list"] = M{"sessions": sessions}
					results["session.attach"] = M{"client_id": "client:launch", "view": view}
				}
			} else {
				results["session.view"] = view
			}
			var replies []M
			server.SetReadDeadline(time.Now().Add(time.Second))
			for len(results) > 0 {
				var req M
				if err := server.ReadJSON(&req); err != nil {
					t.Fatalf("requests still waiting on another round trip: %v (%v)", results, err)
				}
				method, p := str(req, "method"), obj(req, "payload")
				if method == "session.bootstrap" {
					ids, tickets := list(p, "attach_session_ids"), asMaps(p, "data_tickets")
					if len(ids) != 1 || ids[0] != sid || str(p, "event_scope") != "session" ||
						len(tickets) != 1 || str(tickets[0], "creator_name") != terminal ||
						str(tickets[0], "subprotocol") != dataProtocol || str(tickets[0], "data_ref_id") != "terminal" {
						t.Fatal("wrong bootstrap target", req)
					}
				} else if method != "session.list" && str(p, "session_id") != sid {
					t.Fatal("wrong session", req)
				}
				if method == "block.method" {
					if str(p, "block_id") != bid {
						t.Fatal("wrong block", req)
					}
					method = str(p, "method")
				}
				if method == "data.connect" && (str(p, "subprotocol") != dataProtocol ||
					str(p, "block_id") != bid || str(p, "data_ref_id") != "terminal") {
					t.Fatal("wrong launch ticket target", req)
				}
				data, ok := results[method]
				if !ok {
					t.Fatal("unexpected or duplicate request", req)
				}
				delete(results, method)
				replies = append(replies, M{"type": "response", "id": req["id"], "payload": data})
			}
			for i := len(replies) - 1; i >= 0; i-- {
				if err := server.WriteJSON(replies[i]); err != nil {
					t.Fatal(err)
				}
			}
			select {
			case err := <-done:
				if err != nil {
					t.Fatal(err)
				}
			case <-time.After(time.Second):
				t.Fatal("desktop requested more data after launch was complete")
			}
			if tc.gone {
				if d.details[bid] != nil || isSession && d.attached[sid] || d.upgrade != nil || d.launchTicket != nil {
					t.Fatal("resurrected a closed terminal", d.details, d.attached)
				}
				return
			}
			if tc.legacy {
				if d.launchTicket != nil || d.upgrade == nil {
					t.Fatal("legacy server must request its ticket only after attachment")
				}
			} else if d.launchTicket == nil || str(d.launchTicket.result, "ticket") != "launch" {
				t.Fatal("missing ticket for live pane")
			}
			got := d.details[bid]
			if !d.attached[sid] || got["cwd"] != "/lab" || got["program"] != "zsh" || got["title"] != "prompt" || got["state"] != "working" {
				t.Fatal("missing launch state", got)
			}
		})
	}
}

// Hold every control response until we receive the greeting. Then fail
// either the resize or the claim and verify the early stream is discarded.
func TestLaunchMeasuredMount(t *testing.T) {
	for _, failure := range []string{"", "resize", "session.own_block"} {
		t.Run(first(failure, "success"), func(t *testing.T) {
			control, peer := testSocketPair(t, controlProtocol)
			data, display := testSocketPair(t, dataProtocol)
			sid, bid := id("session"), id("block")
			dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
			dial.ready <- data
			ticket := bytes.Repeat([]byte{42}, 16)
			d := &publicDesktop{publicClient: publicConnection(control, ""), clientID: "me",
				upgrade: dial, prepared: bid, preparedAt: time.Now(), sizes: map[string]terminalSizeRequest{},
				launchTicket: &controlQuery{params: M{"session_id": sid, "block_id": bid},
					result: M{"ticket": base64.RawURLEncoding.EncodeToString(ticket)}}}
			d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{M{"block_id": bid}}}}}}}
			_, m, err := d.watch(M{"blocks": []any{bid}, "interactive": bid, "prefetch_session_id": sid,
				"sizes": M{bid: M{"cols": 87.0, "rows": 31.0, "cell_width_px": 9.0, "cell_height_px": 18.0}}})
			if err != nil || m.restoringSession(bid) != sid || d.upgrade != nil || d.launchTicket != nil {
				t.Fatal("missing measured mount or reused ticket", err)
			}
			var replies []M
			for _, want := range []string{"resize", "modes", "session.own_block"} {
				var req M
				if err := peer.ReadJSON(&req); err != nil {
					t.Fatal(err)
				}
				p := obj(req, "payload")
				if first(str(p, "method"), str(req, "method")) != want || str(p, "session_id") != sid {
					t.Fatal("unexpected grid request", req)
				}
				if want == "resize" && (num(obj(p, "args"), "columns", 0) != 87 || num(obj(p, "args"), "cell_height_px", 0) != 18) {
					t.Fatal("wrong grid", req)
				}
				reply := M{"type": "response", "id": req["id"], "payload": M{"screen": "primary"}}
				if want == failure {
					reply["error"] = M{"message": "closed"}
				}
				replies = append(replies, reply)
			}
			done := make(chan error, 1)
			go func() { done <- m.run(d.publicClient) }()
			_, dataTicket, err := display.ReadMessage()
			if err != nil || !bytes.Equal(dataTicket, append([]byte{1}, ticket...)) {
				t.Fatal("greeting waited on the resize or used a different ticket", err)
			}
			welcome := make([]byte, 32)
			welcome[0], welcome[24] = 0x81, 33
			if err := display.WriteMessage(websocket.BinaryMessage, welcome); err != nil {
				t.Fatal(err)
			}
			for i := len(replies) - 1; i >= 0; i-- {
				if err := peer.WriteJSON(replies[i]); err != nil {
					t.Fatal(err)
				}
			}
			if err := <-done; err != nil {
				t.Fatal(err)
			}
			o := m.restoring[0]
			if failure == "" {
				if o.err != nil || o.stream == nil || o.stream.c != data || !o.stream.measuring {
					t.Fatal("display was not handed to the measured pane", o.err)
				}
			} else if o.err == nil || o.stream != nil {
				t.Fatal("failed mount published a stream", failure)
			}
		})
	}
}

func TestLaunchInitialGrid(t *testing.T) {
	for _, tc := range []struct {
		name                 string
		fullscreen, mismatch bool
	}{
		{"shell", false, true}, {"fullscreen", true, false}, {"stale", true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src := newScreen(80, 24)
			defer src.free()
			if tc.fullscreen {
				src.write([]byte("\x1b[?1049h"))
			}
			src.write([]byte("ready"))
			frame := src.render(3)
			if frame == nil {
				t.Skip("requires libghostty")
			}
			data, peer := testSocketPair(t, dataProtocol)
			s := &terminalStream{c: data, measuring: true, size: terminalSizeRequest{cols: 80, rows: 24}}
			if tc.mismatch {
				s.size.cols = 60
			}
			if err := peer.WriteMessage(websocket.BinaryMessage, frame); err != nil {
				t.Fatal(err)
			}
			emitted := errors.New("displayed")
			err := s.read(func(replay bool, b []byte) error {
				if !replay || !bytes.Contains(b, []byte("ready")) {
					t.Fatal("missing prompt")
				}
				return emitted
			})
			want := emitted
			if tc.fullscreen && tc.mismatch {
				want = errLaunchGrid
			}
			if err != want {
				t.Fatal("unexpected first frame", err)
			}
		})
	}
}

// The watch and an optional prepare message may both follow a creation
// reply. Neither should race an extra preview socket against the upgrade.
func TestLaunchSelection(t *testing.T) {
	for _, expired := range []bool{false, true} {
		conn, peer := testSocketPair(t, controlProtocol)
		sid, fresh, other := id("session"), id("block"), id("block")
		cancellations := 0
		dial := &terminalDial{cancel: func() { cancellations++ }}
		d := &publicDesktop{
			publicClient: publicConnection(conn, ""), prepared: fresh, preparedAt: time.Now(), upgrade: dial,
			streams: map[string]*terminalStream{other: {}},
		}
		d.attached[sid] = true
		blocks := []any{M{"block_id": fresh, "creator_name": terminal}, M{"block_id": other, "creator_name": terminal}}
		d.views[sid] = M{"windows": []any{M{"window_id": id("window"), "layers": []any{M{"blocks": blocks}}}}}
		if err := d.prefetch(sid); err != nil || len(d.previews) != 0 {
			t.Fatalf("duplicate preview %v %v", err, d.previews)
		}
		if _, err := d.prepareTab(M{"block_id": fresh}, false); err != nil || d.upgrade != dial || cancellations != 0 {
			t.Fatalf("did not reuse creation upgrade: %v", err)
		}
		target := other
		if expired {
			target = fresh
			d.preparedAt = time.Now().Add(-2 * time.Second)
		}
		if _, err := d.prepareTab(M{"block_id": target}, false); err != nil || d.upgrade != nil || cancellations != 1 {
			t.Fatalf("stale upgrade for %s: %v", target, err)
		}
		if err := d.prefetch(sid); err != nil || len(d.previews) != 1 {
			t.Fatalf("did not restore preview: %v", err)
		}
		var req M
		if err := peer.ReadJSON(&req); err != nil || str(req, "method") != "data.connect" || str(obj(req, "payload"), "block_id") != fresh {
			t.Fatalf("wrong preview request %v %v", req, err)
		}
		d.previews[fresh].close()
	}
}

func TestLaunchOptions(t *testing.T) {
	shell := M{"layout": M{"block": M{"flavor": terminal + ".shell"}}}
	if launchOptions("session.new_window", shell) == nil || launchOptions("session.create", M{"initial_windows": []any{shell}}) == nil {
		t.Fatal("missing shell options")
	}
	for _, params := range []M{
		nil,
		{"layout": M{"split": M{"before": shell, "after": shell}}},
		{"layout": M{"block": M{"flavor": "plugin.tab"}}},
	} {
		if launchOptions("session.new_split", params) != nil {
			t.Fatalf("unexpected shell: %v", params)
		}
	}
	if launchOptions("session.create", M{"initial_windows": []any{shell, shell}}) != nil || launchOptions("session.rename", shell) != nil {
		t.Fatal("ambiguous layout started an upgrade")
	}
}

func TestLaunchTicketMatching(t *testing.T) {
	for _, key := range []string{"session_id", "block_id", "data_ref_id", "subprotocol", "ticket"} {
		row := M{"session_id": "s", "block_id": "b", "data_ref_id": "terminal", "subprotocol": dataProtocol, "ticket": "valid"}
		delete(row, key)
		if bootstrapTicket(M{"data_tickets": []any{row}}, "s", "b") != nil {
			t.Fatalf("accepted a bootstrap ticket without %s", key)
		}
	}
}
