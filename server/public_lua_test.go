package main

import (
	"slices"
	"testing"
	"time"
)

func TestLuaSubscribesOnlyWhenListening(t *testing.T) {
	const sid = "session:demo"
	for _, tt := range []struct {
		name, script string
		scoped       bool
		want         []string
	}{
		{"list", "assert(rex.session.list{})", false, []string{"session.list"}},
		{"timer", "rex.after(.001, function() rex.stop() end)", true, []string{"session.attach"}},
		{"sleep", "rex.sleep(.001)", false, nil},
		{"wait", "rex.wait('session_created',.001); rex.wait('session_created',.001)", true,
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
				case "session.attach":
					if str(p, "session_id") != sid {
						t.Error(p)
					}
					reply["view"] = M{"session_id": sid}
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
