package main

import (
	"testing"
	"time"
)

// Hold every reply until the desktop has asked for the layout and the
// new terminal's metadata. Returning the metadata first must not publish
// a pane the authoritative view no longer contains.
func TestDesktopLaunchRoundTrips(t *testing.T) {
	for _, tc := range []struct {
		method string
		gone   bool
	}{
		{"session.new_window", false},
		{"session.new_split", false},
		{"session.new_layer", false},
		{"session.create", false},
		{"session.new_window", true},
		{"session.create", true},
	} {
		name := tc.method
		if tc.gone {
			name += "/already_closed"
		}
		t.Run(name, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, ""), details: map[string]M{}}
			sid, bid := id("session"), id("block")
			d.active = sid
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
			d.rememberDirectory(tc.method, params, result)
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
			}
			if isSession {
				var sessions []any
				if !tc.gone {
					sessions = append(sessions, M{"session_id": sid})
				}
				results["session.list"] = M{"sessions": sessions}
				results["session.attach"] = M{"client_id": "client:launch", "view": view}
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
				if method != "session.list" && str(p, "session_id") != sid {
					t.Fatal("wrong session", req)
				}
				if method == "block.method" {
					if str(p, "block_id") != bid {
						t.Fatal("wrong block", req)
					}
					method = str(p, "method")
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
				if d.details[bid] != nil || isSession && d.attached[sid] {
					t.Fatal("resurrected a closed terminal", d.details, d.attached)
				}
				return
			}
			got := d.details[bid]
			if !d.attached[sid] || got["cwd"] != "/lab" || got["program"] != "zsh" || got["title"] != "prompt" || got["state"] != "working" {
				t.Fatal("missing launch state", got)
			}
		})
	}
}
