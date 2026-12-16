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
