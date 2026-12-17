package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestLuaExecRejectsInvalidCallsBeforeLaunch(t *testing.T) {
	f := setup(t)
	k := f.create()
	marker := filepath.Join(t.TempDir(), "launched")
	code := fmt.Sprintf(`
local argv = {"/bin/sh", "-c", 'echo started > "$1"', "test", %q}
local function reject(run, args, opts, message)
  local value, err = run(args, opts)
  assert(value == nil and err:find(message, 1, true), tostring(err))
end
for _,run in ipairs({rex.exec, rex.exec.start, rex.exec.session}) do
  reject(run, {}, nil, "argv is empty")
  reject(run, {"/bin/echo", foo=1}, nil, "list of strings")
  reject(run, {"/bin/echo", [3]="gap"}, nil, "list of strings")
  reject(run, {"/bin/echo", false}, nil, "argv item 2")
  reject(run, argv, "unused", "options must be a table")
  reject(run, argv, {cwd=2}, "cwd must be a string")
  reject(run, argv, {env={["A=B"]="1"}}, "env key A=B")
  reject(run, argv, {env={A=true}}, "false to unset")
  reject(run, argv, {env={A={}}}, "env A must be a string")
  reject(run, argv, {timeout="3"}, "timeout must be a number")
  reject(run, argv, {timeout=0}, "timeout must be more than zero")
  reject(run, argv, {timeout=0/0}, "timeout must be more than zero")
end
reject(rex.exec, argv, {stdin=true}, "stdin = true needs rex.exec.start")
reject(rex.exec, argv, {stdout=function() end}, "stdout = function needs rex.exec.start")
reject(rex.exec, argv, {detach=true}, "detach = true needs rex.exec.start")
reject(rex.exec.start, argv, {stderr=1}, "stderr must be true, false or a function")
reject(rex.exec.start, argv, {clear_env="false"}, "clear_env must be a boolean")
reject(rex.exec.session, argv, {block={}}, "block must be a block ID")
reject(rex.exec.session, argv, {block=rex.block()}, "got userdata")
reject(rex.exec.session, argv, {block="block:bad"}, "invalid block ID UUID")
reject(rex.exec.session, argv, {interactive=1}, "interactive must be a boolean")
for _,n in ipairs({0, 0.5, 2147483648}) do
  reject(rex.exec.session, argv, {max_bytes=n}, "max_bytes must be a whole number")
end
return true`, marker)
	if f.call("lua.run", M{"script": code, "block_id": k})["result"] != true {
		t.Fatal("missing script result")
	}
	if _, err := os.Stat(marker); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("unexpected command marker, stat error %v", err)
	}
}

func TestLuaExecOptions(t *testing.T) {
	f := setup(t)
	k := f.create()
	code := `
local options = {env={NUMBER=42}, unknown=function() error("called") end}
options.extra = options
local r = assert(rex.exec({"/bin/sh","-c",'echo "$NUMBER" "$1"', "test", 7},options))
assert(r.stdout == "42 7\n" and options.env.NUMBER == 42)
local job = assert(rex.exec.session({"/bin/echo", 1234},
    {block={id=rex.block_id}, session_id="ignored", max_bytes=3}))
assert(job.truncated)
return job.output`
	if got := f.call("lua.run", M{"script": code, "block_id": k})["result"]; got != "123" {
		t.Fatalf("session output = %v", got)
	}
}
