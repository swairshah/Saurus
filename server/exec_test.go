package main

import (
	"errors"
	"os"
	"syscall"
	"testing"
	"time"
)

func TestLuaExec(t *testing.T) {
	f := setup(t)
	k := f.create()
	t.Setenv("SAURUS_REMOVE_TEST", "must go")
	code := `
 local wrong,err=rex.exec({"saurus-missing-program"})
 assert(not wrong and err)
 local res=assert(rex.exec({"sh","-c","test -z \"$SAURUS_REMOVE_TEST\" && printf %s \"$MSG\"; echo warning >&2; exit 3"},
  {env={SAURUS_REMOVE_TEST=false,MSG="hello"},stderr=false}))
 assert(not res.ok and res.code==3 and res.stdout=="hello" and res.stderr==nil and res.output==nil and res.exit_code==nil)
 local input,other="",""
 local h=assert(rex.exec.start({"/bin/sh","-c","cat; printf end >&2"},{
 stdin=true,stdout=function(t) input=input..t end,stderr=function(t) other=other..t end}))
 assert(h.pid>0 and h:running())
 local r,e=h:wait(0.01)
 assert(not r and e=="timeout")
 assert(h:write("hello "))
 assert(h:write("世界"))
 assert(select("#",h:close_stdin())==0)
 assert(select("#",h:close_stdin())==0)
 local wrote,reason=h:write("closed")
 assert(wrote==nil and reason=="h:write: stdin is closed")
 local done=assert(h:wait(3))
 assert(done.ok and done.stdout==nil and done.stderr==nil and done.timed_out==nil and done.truncated==nil)
 assert(input=="hello 世界" and other=="end" and not h:running())
 local sig=assert(rex.exec.start({"/bin/sleep","8"}))
 assert(sig:kill("SIGTERM"))
 assert(sig:wait(2).signal=="SIGTERM")
 assert(rex.exec({"/bin/sleep","2"},{timeout=0.03}).timed_out)
 local term=assert(rex.exec.session({"/bin/sh","-c","test -t 0 && test -t 1 && printf '\\033[32m%s\\033[0m\\n' \"$PAGER\""},
  {block=rex.block_id}))
 assert(term.ok and term.stdout==nil and term.stderr==nil and term.output=="cat",term.output)
 local truncated=assert(rex.exec.session({"/bin/echo","abcdef"},{max_bytes=3}))
 assert(truncated.ok and truncated.output=="abc" and truncated.truncated)
 local child=assert(rex.exec.start({"/bin/sleep","4"}))
 return child.pid
 `
	pid := int(num(f.call("lua.run", M{"script": code, "block_id": k}), "result", 0))
	if pid <= 0 {
		t.Fatal("no pid")
	}
	deadline := time.Now().Add(2 * time.Second)
	for !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
		if time.Now().After(deadline) {
			t.Fatal("command outlived action")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestLuaProcessHandles(t *testing.T) {
	f := setup(t)
	f.create()
	script := `
local h = assert(rex.exec.start({"/bin/cat"}, {stdin=true, timeout=5}))
assert(type(h) == "userdata" and type(h.pid) == "number" and h.status == nil)
assert(not pcall(function() h.pid = 0 end))
assert(not pcall(h.wait, {}))
for _,bad in ipairs({-1, 0/0, "1", false}) do
  local ok, err = pcall(h.wait, h, bad)
  assert(not ok and err:find("h:wait: seconds must be", 1, true))
end
local poll, reason = h:wait(0)
assert(poll == nil and reason == "timeout" and h:running())
assert(h:kill(0) and h:kill("0"))
local sent, err = h:kill(-1)
assert(sent == nil and err == "h:kill: invalid signal number -1")
sent, err = h:kill("missing")
assert(sent == nil and err == 'h:kill: unknown signal "missing"')
assert(h:write(42))
h:close_stdin()
local first = assert(h:wait(3))
assert(first.stdout == "42" and first == h:wait(0) and h:kill())
local other = assert(rex.exec.start({"/bin/echo", "other"}))
assert(other.wait == h.wait and h.wait(other) == other:wait())
assert(other:wait().stdout == "other\n")
other:close_stdin()
local wrote, why = other:write("no input")
assert(wrote == nil and why:find("stdin is not open", 1, true))
assert(not pcall(other.write, other, false))
local short = assert(rex.exec.start({"/bin/echo"}, {stdin=true}))
assert(short:wait().ok)
wrote, why = short:write("exited")
assert(wrote == nil and why == "h:write: stdin is closed")
for _,signal in ipairs({"15", 15, "SigTerm"}) do
  local child = assert(rex.exec.start({"/bin/cat"}, {stdin=true, timeout=5}))
  assert(child:kill(signal))
  assert(child:wait(3).signal == "SIGTERM")
end
return true`
	if f.call("lua.run", M{"script": script})["result"] != true {
		t.Fatal("missing handle test result")
	}
}

func TestStreamingCallbackDuringSleep(t *testing.T) {
	f := setup(t)
	f.create()
	script := `local text=""
 local h=assert(rex.exec.start({"/bin/echo","hello"},{stdout=function(chunk) text=text..chunk end}))
 for i=1,30 do if text~="" then break end;rex.sleep(0.03) end
 assert(text=="hello\n")
 assert(h:wait().ok)
 return text`
	if str(f.call("lua.run", M{"script": script}), "result") != "hello\n" {
		t.Fatal("missing result")
	}
}

func TestCLIJobOutput(t *testing.T) {
	f := setup(t)
	r := newRuntime(f.d)
	defer r.L.Close()
	defer r.finishWork()
	r.scope().cliReady = make(chan struct{}, 1)
	script := `
local seen = ""
local a = assert(rex.exec.start({"/bin/echo","held"},{stdout=function(chunk) seen=seen..chunk end}))
local total = 0
local echo = assert(rex.exec.start({"/bin/cat"},{
  stdin=true, timeout=5, stdout=function(chunk)
    assert(chunk==string.rep("x",#chunk))
    total=total+#chunk
  end
}))
-- The echo exceeds both the OS pipe and the buffered callback queue.
-- The write must make progress without triggering the unrelated callback.
local size = 3*1024*1024
assert(echo:write(string.rep("x",size)))
echo:close_stdin()
assert(echo:wait(4).ok and total==size)
for i=1,34 do assert(rex.exec({"/usr/bin/true"}).ok) end
assert(seen=="")
assert(a:wait(2).ok and seen=="held\n")
assert(echo:wait().ok and total==size)
`
	if err := r.L.DoString(script); err != nil {
		t.Fatal(err)
	}
	if n := len(r.scope().jobs); n >= 32 {
		t.Fatalf("retained %d completed jobs", n)
	}
}

func TestLuaActionExec(t *testing.T) {
	f := setup(t)
	f.create()
	code := `rex.action{name="status",title="Status",run=function(ctx)
 local h=assert(rex.exec.start({"echo","ready"},{clear_env=true,env={PATH="/bin:/usr/bin"}}))
 return h:wait().stdout
 end}`
	if e := os.WriteFile(configPath(), []byte(code), 0600); e != nil {
		t.Fatal(e)
	}
	f.call("server.config_reload", M{})
	if str(f.call("client.action", M{"action": "status"}), "result") != "ready\n" {
		t.Fatal("action lost result")
	}
}

func TestCLIActionSessionExec(t *testing.T) {
	f := setup(t)
	key := f.create()
	f.p.Info = M{"kind": "cli"}
	code := `rex.action{name="context_job",title="Context",run=function(ctx)
  assert(rex.session_id == nil and ctx.session_id)
  local opts={block=ctx.block_id,shell="none"}
  local result=assert(rex.exec.session({"/bin/echo","selected"}, opts))
  assert(opts.session_id==nil)
  return result.output
end}`
	if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	got := f.call("client.action", M{"action": "context_job", "block_id": key})
	if str(got, "result") != "selected" {
		t.Fatalf("session command lost the CLI action context: %v", got)
	}
}

func TestLuaProcessSuspension(t *testing.T) {
	f := setup(t)
	original := f.create()
	other := &Peer{ID: "client:other", Info: M{"kind": "app"}, done: make(chan struct{})}
	code := `
 local marker = 0
 rex.action{name="bump",title="Bump",run=function() marker=marker+1;return marker end}
 rex.action{name="owner",title="Owner",run=function(c) return c.client_id end}
 rex.action{name="run",title="Sleep",run=function(ctx,a)
  local function check()
    assert(rex.client_id==nil and rex.args==nil)
    assert(rex.invoke("owner")==ctx.client_id and rex.block().id==ctx.block_id)
  end
  local before=marker
  local argv={"/bin/sh","-c",'touch "$1"; while [ ! -f "$2" ]; do sleep .02; done; printf complete',"gate",a.ready,a.finish}
  local result
  rex.client.queue("first",{name=a.kind})
  if a.kind=="nested" then
    local text=""
    local outer=assert(rex.exec.start({"/bin/echo","go"},{stdout=function()
      local inner=assert(rex.exec.start(argv,{timeout=5,stdout=function(s)
        check()
        text=text..s
      end}))
      assert(inner:wait().ok)
      check()
    end}))
    result=assert(outer:wait())
    assert(text=="complete")
  elseif a.kind=="stream" then
    local text=""
    local h=assert(rex.exec.start(argv,{timeout=5,stdout=function(s)
     check()
     text=text..s
    end}))
    result=assert(h:wait())
    assert(text=="complete")
  elseif a.kind=="session" or a.kind=="session-reload" then
    result=assert(rex.exec.session(argv,{timeout=5,block=ctx.block_id}))
    assert(result.output=="complete")
  else
    result=assert(rex.exec(argv,{timeout=5}))
    assert(result.stdout=="complete")
  end
  assert(result.ok)
  check()
  rex.client.queue("last",{name=a.kind})
  return marker-before
 end}`
	if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	for _, kind := range []string{"sync", "stream", "nested", "session", "reload", "session-reload"} {
		reload := kind == "reload" || kind == "session-reload"
		dir := t.TempDir()
		ready, finish := dir+"/ready", dir+"/finish"
		out := make(chan routeResult, 1)
		go func() {
			data, err := f.d.action(f.p, "client.action", M{"action": "run", "block_id": original, "args": M{"kind": kind, "ready": ready, "finish": finish}})
			out <- routeResult{data, err}
		}()
		for end := time.Now().Add(3 * time.Second); ; {
			if _, err := os.Stat(ready); err == nil {
				break
			}
			if time.Now().After(end) {
				t.Fatal("process did not start")
			}
			time.Sleep(5 * time.Millisecond)
		}
		if reload {
			f.call("server.config_reload", M{})
		} else {
			if _, err := f.d.action(other, "client.action", M{"action": "bump"}); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(finish, nil, 0600); err != nil {
				t.Fatal(err)
			}
		}
		select {
		case result := <-out:
			f.d.Lock()
			onlyOriginal := len(f.d.blocks) == 1 && f.d.blocks[original] != nil
			f.d.Unlock()
			if !onlyOriginal {
				t.Fatalf("unexpected pane left by %s", kind)
			}
			if reload {
				var failure *requestError
				if !errors.As(result.err, &failure) || failure.code != "conflict" {
					t.Fatal(result)
				}
				continue
			}
			data, _ := result.value.(M)
			if result.err != nil || num(data, "result", 0) != 1 || len(list(data, "client_actions")) != 2 {
				t.Fatalf("%s: %v %v", kind, data, result.err)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("action remained suspended")
		}
	}
}
