package main

import (
	"slices"
	"testing"
	"time"
)

func TestLuaSplitAnchorScope(t *testing.T) {
	leaf := func(id string) M { return M{"block_id": id} }
	divided := func(id string, before, after M) M {
		return M{"split": M{"split_id": id, "before": before, "after": after}}
	}
	inner := divided("split:inner", leaf("a"), leaf("b"))
	layout := divided("split:root", leaf("c"), inner)
	view := M{"windows": []any{M{
		"window_id": "window:target", "focused_block_id": "c",
		"layers": []any{M{"layout": layout}},
	}}}
	client := publicClient{active: "session:other", views: map[string]M{"session:target": view}}
	for _, anchor := range []string{"split:root", "split:inner"} {
		sid, wid, bid, err := client.scope(M{"anchor_id": anchor})
		if err != nil || sid != "session:target" || wid != "window:target" || bid != "" {
			t.Fatalf("scope for %s: %q %q %q %v", anchor, sid, wid, bid, err)
		}
	}
	// An explicit session is authoritative even when its snapshot is old.
	sid, _, bid, err := client.scope(M{"session_id": "session:new", "anchor_id": "split:fresh"})
	if err != nil || sid != "session:new" || bid != "" {
		t.Fatalf("uncached split: %q %q %v", sid, bid, err)
	}
	if _, _, _, err := client.scope(M{"anchor_id": "split:missing"}); err == nil {
		t.Fatal("a missing split must not fall back to the active pane")
	}
}

func TestLuaSubscribesOnlyWhenListening(t *testing.T) {
	const sid = "session:demo"
	for _, tt := range []struct {
		name, script string
		scoped       bool
		want         []string
	}{
		{"list", "assert(rex.session.list{})", false, []string{"session.list"}},
		{"newer server", "assert(rex.session.future_operation{})", false, []string{"session.future_operation"}},
		{"older server", `local ok,v,e=pcall(rex.session.view,{session_id="session:ba5dcb60-ab8e-4ab7-8189-8d472bb7ea12"})
			assert(ok and v==nil and e:find("unavailable"), tostring(v or e))`, false, []string{"session.view"}},
		{"timer", "rex.after(.001, function() rex.stop() end)", true, []string{"session.attach"}},
		{"sleep", "rex.sleep(.001)", false, nil},
		{"wait", "rex.wait('session_created',.001); rex.wait('session_created',.001)", true,
			[]string{"session.attach", "session.attach_all"}},
		{"own attachment", "local e,c=rex.wait('client_connected',{},.1); assert(e and e.client_id=='self' and c.client_id==e.client_id and c.session_id=='session:demo')", true,
			[]string{"session.attach", "session.attach_all"}},
		{"listener", "rex.on('session_created',function() end); assert(rex.session.list{})", false,
			[]string{"session.list", "session.attach_all"}},
		{"wait and listen", "rex.on('session_created',function() end); rex.wait('session_created',.001)", false,
			[]string{"session.attach_all"}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			client := publicConnection(conn, "")
			params := M{"script": tt.script}
			if tt.scoped {
				params["session_id"] = sid
			}
			done := make(chan error, 1)
			go func() {
				_, err := client.runLua(params, &doInvocation{duration: 100 * time.Millisecond})
				done <- err
				conn.Close()
			}()
			var got []string
			for {
				var request M
				if err := server.ReadJSON(&request); err != nil {
					break
				}
				method, p := str(request, "method"), obj(request, "payload")
				got = append(got, method)
				reply := M{}
				switch method {
				case "session.view":
					failure := M{"code": "method_not_found", "status": 404, "message": "unavailable"}
					if err := server.WriteJSON(M{"type": "response", "id": request["id"], "error": failure}); err != nil {
						t.Fatal(err)
					}
					continue
				case "session.attach":
					if str(p, "session_id") != sid {
						t.Error(p)
					}
					reply["view"] = M{"session_id": sid}
					if tt.name == "own attachment" {
						event := wireEvent("client_connected", M{"session_id": sid, "client_id": "self"})
						if err := server.WriteJSON(M{"type": "event", "payload": event}); err != nil {
							t.Fatal(err)
						}
					}
				case "session.attach_all":
					if str(p, "event_scope") != "all" {
						t.Error(p)
					}
				}
				if err := server.WriteJSON(M{"type": "response", "id": request["id"], "payload": reply}); err != nil {
					t.Fatal(err)
				}
			}
			select {
			case err := <-done:
				if err != nil || !slices.Equal(got, tt.want) {
					t.Fatalf("calls %v, want %v, error %v", got, tt.want, err)
				}
			case <-time.After(time.Second):
				t.Fatal("Lua script did not finish")
			}
		})
	}
}
