package main

import (
	"errors"
	"os"
	"testing"
	"time"

	lua "github.com/yuin/gopher-lua"
)

// Hold one old instruction at a known boundary. A successful reload must
// stop the old stack before its next side effect, not just discard its reply.
func TestLuaReloadCancelsRunningStack(t *testing.T) {
	for _, tc := range []struct {
		name string
		next string
		fail bool
	}{
		{"valid", "rex.bind('ctrl+b', 'pane.balance')", false},
		{"invalid", "unfinished(", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := setup(t)
			const code = `rex.action{name="busy",title="Busy",run=function()
				pause()
				record()
				return 7
			end}`
			write := func(code string) {
				t.Helper()
				if err := os.WriteFile(configPath(), []byte(code), 0600); err != nil {
					t.Fatal(err)
				}
			}
			write(code)
			f.call("server.config_reload", M{})
			entered, resume := make(chan struct{}), make(chan struct{})
			recorded := false
			r := f.d.config
			r.Lock()
			r.root.SetGlobal("pause", r.root.NewFunction(func(*lua.LState) int {
				close(entered)
				<-resume
				return 0
			}))
			r.root.SetGlobal("record", r.root.NewFunction(func(*lua.LState) int {
				recorded = true
				return 0
			}))
			r.Unlock()

			done := make(chan error, 1)
			go func() {
				_, err := f.d.action(f.p, "client.action", M{"action": "busy"})
				done <- err
			}()
			select {
			case <-entered:
			case <-time.After(3 * time.Second):
				close(resume)
				t.Fatal("action never entered")
			}
			write(tc.next)
			err := f.d.reload()
			close(resume)
			if (err != nil) != tc.fail {
				t.Fatalf("reload error %v", err)
			}
			select {
			case err := <-done:
				var conflict *requestError
				if tc.fail && err != nil || !tc.fail && (!errors.As(err, &conflict) || conflict.code != "conflict") {
					t.Fatalf("action result %v", err)
				}
				if recorded != tc.fail {
					t.Fatalf("post-reload side effect %t", recorded)
				}
			case <-time.After(3 * time.Second):
				t.Fatal("action never returned")
			}
		})
	}
}
