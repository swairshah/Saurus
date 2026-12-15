package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestLuaEventDispatch(t *testing.T) {
	f := setup(t)
	k := f.create()
	code := `
 local found={}
 local function record(tag)
   return function(c,e)
     assert(c.origin=="event" and c.block_id==e.block_id and rex.block_id==e.block_id)
     assert(e.type=="block_event" and e.name=="child_exited")
     assert(e.payload.exit_code==6 and e.exit_code==6 and e.error)
     assert(e.creator_name=="com.superlogical.terminal" and e.payload~=e)
     assert(rex.json.encode(e))
     found[tag]=true
   end
 end
 rex.on("block_event",record("all"))
 rex.on("terminal.child_exited",record("short"))
 rex.on("com.superlogical.terminal.child_exited",record("long"))
 local original=rex.block_id
 local b=assert(rex.session.new_block{flavor="com.superlogical.terminal.shell",
   options={shell="none",command={"/bin/sh","-c","exit 6"}}})
 local e,c=rex.wait("com.superlogical.terminal.child_exited",{block_id=b.block_id},2)
 assert(e and c.block_id==b.block_id and c.session_id==rex.session_id)
 assert(found.all and found.short and found.long)
 assert(rex.block_id==original)
 rex.stop(0)
 `
	if num(f.call("lua.run", M{"script": code, "block_id": k}), "exit_code", -1) != 0 {
		t.Fatal("event script failed")
	}
}

func TestLuaSessionStartup(t *testing.T) {
	if _, err := os.Stat("/bin/zsh"); err != nil {
		t.Skip("zsh unavailable")
	}
	dir := t.TempDir()
	t.Setenv("ZDOTDIR", dir)
	t.Setenv("HOME", dir)
	t.Setenv("SHELL", "/bin/zsh")
	if err := os.WriteFile(filepath.Join(dir, ".zprofile"), []byte("echo 'profile banner'\nexport SHELL_TEST=login\nexport PAGER=less\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, ".zshrc"), []byte("echo 'interactive banner'\nexport SHELL_TEST=interactive\n"), 0600); err != nil {
		t.Fatal(err)
	}
	f := setup(t)
	k := f.create()
	code := `
 for _,interactive in ipairs({false,true}) do
   local r=assert(rex.exec.session({"/bin/sh","-c",'printf "%s/%s" "$SHELL_TEST" "$PAGER"'},{interactive=interactive}))
   assert(r.ok and r.output==(interactive and "interactive/cat" or "login/cat"),r.output)
 end
 return true
 `
	if !flag(f.call("lua.run", M{"script": code, "block_id": k}), "result", false) {
		t.Fatal("session startup")
	}
	var buf bytes.Buffer
	gate := afterStartup{marker: []byte("marker"), target: &buf}
	for _, s := range []string{"headerma", "rk", "ertext", "!"} {
		gate.Write([]byte(s))
	}
	if buf.String() != "text!" {
		t.Fatal(buf.String())
	}
}

func TestBindingInspection(t *testing.T) {
	f := setup(t)
	script := `
 local fn=function(ctx,e) return ctx.origin=="key" and e.keybinding=="b" and e.prefix[1]=="ctrl+a" end
 rex.bind("ctrl+a>b",fn)
 rex.bind("resize/right","pane.resize",{direction="right"})
 rex.mode("other",{exclusive=true})
 rex.bind("resize/left","pane.resize",{direction="left"})
 local all=rex.bindings()
 assert(#all==3 and all[1].fn==fn and not all[1].action and all[1].source:find("init.lua"))
 assert(rex.modes()[1].name=="resize" and rex.modes()[2].exclusive)
 assert(#rex.bindings{mode="resize",action="pane.resize"}==2)
 assert(rex.unbind(all[2])==1 and #rex.bindings{mode="resize"}==1)
 assert(rex.unbind{mode="resize"}==1 and #rex.modes()==1)
 assert(rex.unbind("ctrl+a>b","other")==0)
 rex.bind("q",fn)
 assert(rex.unbind("q",fn)==1)
 assert(#rex.bindings()==1)
 `
	if err := os.WriteFile(configPath(), []byte(script), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	key := f.create()
	out := f.call("client.action", M{"origin": "key", "action": "__key_ctrl+a>b", "block_id": key, "args": M{"prefix": []string{"ctrl+a"}, "keybinding": "b"}})
	if !flag(out, "result", false) {
		t.Fatal(out)
	}
}
