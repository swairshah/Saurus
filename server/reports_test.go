package main

import (
	"reflect"
	"testing"

	"github.com/charmbracelet/x/vt"
)

func TestTerminalReports(t *testing.T) {
	screen := vt.NewEmulator(80, 24)
	defer screen.Close()
	var got []M
	record := func(name string, p M) {
		p["name"] = name
		got = append(got, p)
	}
	registerTerminalReports(screen, record, func(p M) { record("progress_report", p) })
	// Include BEL and ST terminators, chunk boundaries, empty fields and
	// unknown OSC 9 progress states, which Rex treats as ordinary messages.
	for _, command := range []string{
		"9;4;0", "9;Ready", "777;notify;Build;hello;world", "777;notify;missing",
		"9;4;1", "9;4;1;174", "9;4;2;bad", "9;4;3;15", "9;4;4;20",
		"9;4;0", "9;4;0", "9;4;5;44",
	} {
		for _, b := range []byte("\x1b]" + command + "\x1b\\") {
			screen.Write([]byte{b})
		}
	}
	screen.WriteString("\x1b]777;notify;;完了\a")
	want := []M{
		{"name": "desktop_notification", "title": "", "body": "Ready"},
		{"name": "desktop_notification", "title": "Build", "body": "hello;world"},
		{"name": "progress_report", "state": "set", "progress": 0},
		{"name": "progress_report", "state": "set", "progress": 100},
		{"name": "progress_report", "state": "error"},
		{"name": "progress_report", "state": "indeterminate"},
		{"name": "progress_report", "state": "pause", "progress": 20},
		{"name": "progress_report", "state": "remove"},
		{"name": "desktop_notification", "title": "", "body": "4;5;44"},
		{"name": "desktop_notification", "title": "", "body": "完了"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %#v, want %#v", got, want)
	}
}

func TestTerminalReportsLua(t *testing.T) {
	f := setup(t)
	key := f.create()
	code := `
 local b=assert(rex.session.new_block{flavor="com.superlogical.terminal.shell",
   options={shell="none",command={"/bin/sh","-c",[[printf '\033]777;notify;Build;Ready\007\033]9;4;1;3\007\033]9;4;1;12\007\033]9;4;1;70\007'; exec /bin/cat]]}}})
 local filter={block_id=b.block_id}
 local ev,ctx=rex.wait("terminal.desktop_notification",filter,2)
 assert(ev and ctx.block_id==b.block_id and ev.title=="Build" and ev.payload.body=="Ready")
 local first=assert(rex.wait("terminal.progress_report",filter,2))
 local last=assert(rex.wait("com.superlogical.terminal.progress_report",filter,2))
 assert(first.state=="set" and first.progress==3 and last.payload.progress==70)
 return true
 `
	if !flag(f.call("lua.run", M{"script": code, "block_id": key}), "result", false) {
		t.Fatal("Lua did not receive the terminal reports")
	}
}
