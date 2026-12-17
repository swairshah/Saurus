package main

import (
	"fmt"
	"os"
	"testing"
	"time"
)

// A configuration listener may be running a tool when the user invokes a
// shortcut. The tool can even be waiting for that shortcut's side effect.
func TestEventJobAllowsKeyWhilePreservingEventOrder(t *testing.T) {
	for _, kind := range []string{"exec", "stream", "session"} {
		t.Run(kind, func(t *testing.T) {
			f := setup(t)
			bid := f.create()
			dir := t.TempDir()
			code := fmt.Sprintf(`
local dir, kind, pane = %q, %q, %q
local log = {}
rex.bind("x", function(ctx, ev)
  assert(ctx.origin=="key" and ctx.block_id==pane and ev.block_id==pane)
  assert(rex.block_id==nil and rex.session_id==nil and rex.args==nil)
  table.insert(log,"key")
  assert(io.open(dir.."/go","w")):close()
  return true
end)
rex.on("window_label_changed",function(ctx,ev)
  if ev.label=="next" then table.insert(log,"next");return end
  local args=rex.args
  local function check()
    assert(ctx.origin=="event" and ctx.session_id==rex.session_id and ctx.session_id~=nil)
    assert(rex.client_id==nil and rex.args==args)
  end
  check()
  table.insert(log,"waiting")
  local argv={"/bin/sh","-c",'touch "$1/ready"; while [ ! -e "$1/go" ]; do sleep .02; done; printf done',"sync",dir}
  local result
  if kind=="stream" then
    local text=""
    local job=assert(rex.exec.start(argv,{timeout=3, stdout=function(s) check();text=text..s end}))
    result=assert(job:wait())
    assert(text=="done")
  elseif kind=="session" then
    result=assert(rex.exec.session(argv,{timeout=3}))
    assert(result.output=="done")
  else
    result=assert(rex.exec(argv,{timeout=3}))
    assert(result.stdout=="done")
  end
  check()
  assert(result.ok)
  table.insert(log,"resumed")
end)
rex.action{name="trace",title="Trace",run=function() return table.concat(log,",") end}
`, dir, kind, bid)
			if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
				t.Fatal(err)
			}
			f.call("server.config_reload", M{})
			emit := func(label string) {
				f.d.Lock()
				f.d.event("window_label_changed", M{"session_id": f.d.Active, "label": label})
				f.d.Unlock()
			}
			emit("go")
			for end := time.Now().Add(2 * time.Second); ; {
				if _, err := os.Stat(dir + "/ready"); err == nil {
					break
				}
				if time.Now().After(end) {
					t.Fatal("listener did not start its job")
				}
				time.Sleep(5 * time.Millisecond)
			}
			emit("next")
			got := f.call("client.key", M{"block_id": bid, "key": M{"key": "key_x", "text": "x"}})
			if !flag(got, "handled", false) {
				t.Fatal(got)
			}
			for end := time.Now().Add(2 * time.Second); ; {
				trace := str(f.call("client.action", M{"action": "trace"}), "result")
				if trace == "waiting,key,resumed,next" {
					break
				}
				if time.Now().After(end) {
					t.Fatalf("listener lost its context or events ran out of order: %q", trace)
				}
				time.Sleep(5 * time.Millisecond)
			}
		})
	}
}
