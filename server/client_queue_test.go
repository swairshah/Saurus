package main

import (
	"encoding/json"
	"os"
	"testing"
)

func TestConfigActionQueue(t *testing.T) {
	f := setup(t)
	if err := os.WriteFile(configPath(), []byte(`
rex.action{name="multi",title="Queue commands",run=function()
  local args={index=2,nested={text="original"}}
  rex.client.queue("client.tab.goto",args)
  args.index=3
  args.nested.text="later"
  assert(not pcall(rex.client.queue," "))
  assert(not pcall(rex.client.queue,"client.tab.next",true))
  rex.client.queue("client.tab.next")
end}
`), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	if _, err := f.d.call(f.p, "client.action", M{"action": "multi", "client_id": f.p.ID}); err == nil || err.(*requestError).code != "bad_request" {
		t.Fatal("explicit caller override was not rejected", err)
	}
	for _, mode := range []string{"cli", "desktop", "legacy"} {
		if mode != "cli" {
			f.call("saurus.subscribe", M{"action_replies": mode == "desktop"})
			<-f.p.out // initial state
		}
		rows := asMaps(f.call("client.action", M{"action": "multi"}), "client_actions")
		if len(rows) != 2 || str(rows[0], "action") != "client.tab.goto" || str(rows[1], "action") != "client.tab.next" {
			t.Fatal(mode, rows)
		}
		args := obj(rows[0], "args")
		if _, present := rows[1]["args"]; present || num(args, "index", 0) != 2 || str(obj(args, "nested"), "text") != "original" {
			t.Fatal("queue should preserve original arguments and omissions", rows)
		}
		if mode == "legacy" {
			for _, row := range rows {
				var frame M
				if len(f.p.out) == 0 || json.Unmarshal(<-f.p.out, &frame) != nil || frame["type"] != "perform" || frame["action"] != row["action"] || frame["external"] != false {
					t.Fatal("missing legacy desktop command", frame)
				}
			}
		}
		if len(f.p.out) != 0 {
			t.Fatal(mode, "unexpected extra commands")
		}
	}
}
