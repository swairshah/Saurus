package main

import (
	"bytes"
	"encoding/binary"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestAbandonedTerminalUpgrade(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "saurus-upgrade-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := filepath.Join(dir, "server.sock")
	t.Setenv("SAURUS_SOCKET", socket)
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	opened := make(chan struct{})
	disconnected := make(chan error, 1)
	server := http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{Subprotocols: []string{dataProtocol}}
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer c.Close()
		close(opened)
		_, _, err = c.ReadMessage()
		disconnected <- err
	})}
	go server.Serve(listener)
	defer server.Close()
	d := &publicDesktop{publicClient: &publicClient{}}
	d.upgrade = d.startTerminalDial()
	defer d.cancelUpgrade()
	select {
	case <-opened:
	case <-time.After(3 * time.Second):
		t.Fatal("upgrade did not start")
	}
	d.cancelUpgrade()
	select {
	case err := <-disconnected:
		if err == nil {
			t.Fatal("sent a data ticket before watch")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("abandoned connection left open")
	}
}

func TestSnapshotFraming(t *testing.T) {
	// Use a synthetic boundary here. Ghostty still has to validate real payloads.
	header := []byte("GHOSTSNP\x01\x00")
	record := func(tag uint16, payload string) []byte {
		h := make([]byte, 10)
		binary.LittleEndian.PutUint16(h, tag)
		binary.LittleEndian.PutUint32(h[2:], uint32(len(payload)))
		return append(h, []byte(payload)...)
	}
	want := append(append(header, record(1, "encoded")...), record(6, "end")...)
	wire := append(bytes.Clone(want), []byte("live")...)
	for split := 0; split < len(want); split++ {
		var f snapshotFrame
		p, _, e := f.feed(wire[:split])
		if p != nil || e != nil {
			t.Fatal(split, e)
		}
		p, rest, e := f.feed(wire[split:])
		if e != nil || !bytes.Equal(p, want) || string(rest) != "live" {
			t.Fatal(split, e, rest)
		}
	}
	for _, data := range [][]byte{[]byte("GHOSTSNP\x02\x00"), append(header, []byte("\x01\x00\xff\xff\xff\xff\x00\x00\x00\x00")...)} {
		if _, _, e := new(snapshotFrame).feed(data); e == nil {
			t.Fatal("accepted invalid header")
		}
	}
}
func TestNativeSnapshotReplay(t *testing.T) {
	term := newScreen(99, 23)
	defer term.free()
	term.write([]byte("scrollback-界\r\n\x1b[31mred\x1b[0m"))
	snap := term.render(3)
	if snap == nil {
		t.Skip("requires libghostty")
	}
	var frame snapshotFrame
	var replay []byte
	for _, b := range snap {
		msg, _, e := frame.feed([]byte{b})
		if e != nil {
			t.Fatal(e)
		}
		if msg != nil {
			replay = replaySnapshot(msg, terminalSizeRequest{})
		}
	}
	if !bytes.Contains(replay, []byte("scrollback-界")) || !bytes.Contains(replay, []byte("red")) {
		t.Fatal("empty or damaged replay")
	}
	if replaySnapshot(snap[:len(snap)-4], terminalSizeRequest{}) != nil {
		t.Fatal("truncated snapshot decoded")
	}
}
func TestMetadataBoundaries(t *testing.T) {
	prefix := "\x1b_rex1;27;"
	a := "start\x1b[31m\x1b_rex1;28;untouched\x1b\\"
	b := "\x1b_Gunknown\x1b\\end"
	wire := []byte(a + prefix + `{"type":"resize","rows":42}` + "\x1b\\" + b)
	for split := 0; split <= len(wire); split++ {
		f := metadataFilter{prefix: []byte(prefix)}
		var got, meta []byte
		accept := func(p []byte, metadata bool) error {
			if metadata {
				meta = append(meta, p...)
			} else {
				got = append(got, p...)
			}
			return nil
		}
		if err := f.feed(wire[:split], accept); err != nil {
			t.Fatal(err)
		}
		if err := f.feed(wire[split:], accept); err != nil {
			t.Fatal(err)
		}
		if string(got) != a+b || string(meta) != `{"type":"resize","rows":42}` {
			t.Fatalf("frame boundary %d: %q", split, got)
		}
	}
}
func TestQuickFailurePolicy(t *testing.T) {
	f := setup(t)
	sid := str(f.call("session.create", M{"label": "commands"}), "session_id")
	for _, step := range []struct {
		code, ms int
		kept     bool
	}{{5, 10000, true}, {7, 0, false}, {0, 10000, false}} {
		spec := leaf("/bin/sh", "-c", "exit "+string(rune('0'+step.code)))
		obj(obj(spec, "block"), "options")["exit"] = M{"on_completion": true, "quick_exit_threshold_ms": step.ms}
		k := str(f.call("session.new_window", M{"session_id": sid, "layout": spec}), "block_id")
		result := f.call("saurus.wait", M{"target": k, "created": true, "seconds": float64(2)})
		if int(num(result, "exit_code", -1)) != step.code {
			t.Fatal(result)
		}
		f.d.Lock()
		exists := f.d.session(k) != nil
		f.d.Unlock()
		if exists != step.kept {
			t.Fatal(step, exists)
		}
	}
}
func TestPaneUpdatesPreserveLayoutEvents(t *testing.T) {
	c := &publicClient{changed: make(chan struct{}, 1), metadata: map[string]bool{}, revisions: map[string]bool{}}
	pane := M{"session_id": "s", "block_id": "b"}
	for _, event := range []string{"title_changed", "process_changed", "pwd_changed", "program_status_changed", "program_status_removed"} {
		c.event(wireEvent("terminal."+event, pane))
		if !c.metadata["b"] || len(c.revisions) != 0 || c.refreshList || len(c.changed) != 1 {
			t.Fatalf("unexpected refresh for %s", event)
		}
		delete(c.metadata, "b")
		<-c.changed
	}
	c.event(wireEvent("session_view_changed", pane))
	c.event(wireEvent("terminal.process_changed", pane))
	if !c.revisions["s"] || !c.metadata["b"] {
		t.Fatal("coalescing a process event lost the concurrent layout change")
	}
}

func TestPublicWorkBetweenInspections(t *testing.T) {
	c := &publicClient{work: map[string]workReport{}, changed: make(chan struct{}, 1), metadata: map[string]bool{}}
	event := func(name string, payload M) {
		payload["session_id"], payload["block_id"], payload["creator_name"] = "s", "b", terminal
		c.event(wireEvent("terminal."+name, payload))
	}
	const start = "2026-12-16T07:48:32.098470-08:00"
	const finish = "2026-12-16T15:48:32.098478Z"
	work := M{"state": "working", "id": "job", "updated_at": start}
	done := M{"state": "done", "id": "job", "updated_at": finish}
	event("program_status_changed", M{"id": "job", "record": work})
	event("program_status_changed", M{"id": "job", "record": done})
	if len(c.changed) != 1 || !c.work["b"].finished(done) {
		t.Fatal("lost a turn within one desktop refresh")
	}
	for _, record := range []M{
		work, {"id": "job", "state": "error", "updated_at": finish},
		{"id": "job", "state": "idle", "updated_at": "2026-12-16T15:48:32.098469Z"},
		{"id": "other", "state": "done", "updated_at": finish},
		{"id": "job", "state": "done", "updated_at": "bad"},
	} {
		if c.work["b"].finished(record) {
			t.Fatalf("work matched unrelated report %v", record)
		}
	}
	event("program_status_removed", M{"ids": []any{"other"}})
	if !c.work["b"].finished(M{"id": "job", "state": "idle", "updated_at": finish}) {
		t.Fatal("lost idle completion after an unrelated task cleared")
	}
	event("program_status_removed", M{"ids": []any{"job"}})
	inspect := func() M {
		return (paneInspection{
			work: c.work["b"], process: &controlQuery{}, title: &controlQuery{}, status: &controlQuery{},
		}).details()
	}
	if got := inspect(); got["work_started"] != start || got["state"] != nil || got["app"] != nil {
		t.Fatalf("lost the completed turn or restored a cleared status: %v", got)
	}
	for _, state := range []string{"", "blocked", "error", "idle", "done"} {
		event("program_status_changed", M{"id": "job", "record": work})
		if state != "" {
			end := M{"id": "job", "state": state, "updated_at": finish}
			event("program_status_changed", M{"id": "job", "record": end})
		}
		event("program_status_removed", M{"ids": []any{"job"}})
		if got := inspect(); (got["work_started"] == start) != (state == "done" || state == "idle") {
			t.Fatalf("clearing after %q yielded %v", state, got)
		}
	}
	event("program_status_changed", M{"id": "next", "record": M{"id": "next", "state": "error"}})
	if got := inspect(); got["work_started"] != nil {
		t.Fatalf("old completion survived a new task: %v", got)
	}
}

func TestForegroundReportsReuseOnlyKnownChildren(t *testing.T) {
	c := &publicClient{changed: make(chan struct{}, 1), metadata: map[string]bool{},
		foregrounds: map[string]foregroundChange{}}
	process := M{
		"session_id": "s", "block_id": "b",
		"foreground": M{"pid": float64(20), "name": "node", "script": "pi.js", "cwd": "/work", "path": "/usr/bin/node"},
		"ancestors":  []any{M{"pid": float64(10)}},
	}
	c.event(wireEvent("terminal.process_changed", process))
	current := M{"pid": float64(10), "state": "working", "title": "Editor"}
	if c.metadata["b"] || !c.foregrounds["b"].apply(current) || len(c.changed) != 1 {
		t.Fatal("complete event required a second inspection")
	}
	expected := foregroundIdentity{PID: 20, Name: "node", Script: "pi.js", Executable: "node"}
	if current["foreground"] != expected || current["cwd"] != "/work" || current["program"] != "node" ||
		current["state"] != "working" || current["title"] != "Editor" {
		t.Fatalf("incorrect foreground details %v", current)
	}
	if c.foregrounds["b"].apply(M{"pid": float64(30)}) {
		t.Fatal("reused stale child details after a restart")
	}
	c.event(wireEvent("terminal.program_status_changed", process))
	process["foreground"] = M{"pid": float64(10), "name": "zsh", "cwd": "/home"}
	c.event(wireEvent("terminal.process_changed", process))
	if !c.metadata["b"] || !c.foregrounds["b"].apply(current) || current["program"] != "zsh" {
		t.Fatal("return to shell lost a simultaneous status update")
	}
	delete(process, "foreground")
	c.event(wireEvent("terminal.process_changed", process))
	if c.foregrounds["b"].apply(current) {
		t.Fatal("incomplete event replaced the foreground process")
	}
}

func TestPublicEventDelivery(t *testing.T) {
	c := &publicClient{changed: make(chan struct{}, 1), exits: map[string]M{}, metadata: map[string]bool{}, revisions: map[string]bool{}}
	c.event(wireEvent("terminal.child_exited", M{"session_id": "s", "block_id": "b", "exit_code": float64(7)}))
	exit, err := c.waitExit("b", time.Second)
	if err != nil || num(exit, "exit_code", 0) != 7 {
		t.Fatal(exit, err)
	}
	_, err = c.waitExit("unknown", time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "timeout") {
		t.Fatal(err)
	}
}

func TestDesktopReportsOnlySuccessfulAutoCloseOnce(t *testing.T) {
	d := &publicDesktop{
		publicClient: &publicClient{exits: map[string]M{
			"ok": {"exit_code": float64(0)}, "failed": {"exit_code": float64(1)},
			"held": {"exit_code": float64(0)}, "unknown": {},
		}},
		details: map[string]M{"ok": {}, "failed": {}, "held": {}, "manual": {}, "unknown": {}},
	}
	live := map[string]M{"held": {}}
	if exits := d.prunePanes(live); len(exits) != 1 || exits[0] != "ok" {
		t.Fatalf("unexpected completions: %v", exits)
	}
	if exits := d.prunePanes(live); len(exits) > 0 || len(d.details) != 1 {
		t.Fatalf("duplicate completions: %v, details: %v", exits, d.details)
	}
}
