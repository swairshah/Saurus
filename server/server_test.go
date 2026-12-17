package main

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type fixture struct {
	t *testing.T
	d *Server
	p *Peer
}

func setup(t *testing.T) fixture {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("SAURUS_HOME", dir)
	t.Setenv("SAURUS_CONFIG", filepath.Join(dir, "init.lua"))
	d := newServer()
	if e := d.reload(); e != nil {
		t.Fatal(e)
	}
	p := &Peer{ID: id("client"), out: make(chan []byte, 100), done: make(chan struct{}), watch: map[string]*Block{}, Info: M{}}
	d.Lock()
	d.peers[p.ID] = p
	d.Unlock()
	t.Cleanup(func() {
		d.Lock()
		defer d.Unlock()
		d.stopping = true
		for _, b := range d.blocks {
			b.kill()
		}
		d.agents.cleanup()
		d.config.cancel()
		close(p.done)
	})
	return fixture{t, d, p}
}
func (f fixture) call(method string, m M) M {
	f.t.Helper()
	// Marshal requests too, to exercise the same numeric and table types as a wire client.
	var args M
	json.Unmarshal(encoded(m), &args)
	v, e := f.d.call(f.p, method, args)
	if e != nil {
		f.t.Fatalf("%s %v: %v", method, m, e)
	}
	var r M
	if e = json.Unmarshal(encoded(v), &r); e != nil {
		f.t.Fatalf("%s result: %v", method, e)
	}
	return r
}
func leaf(command ...string) M {
	return M{"block": M{"flavor": terminal + ".shell", "options": M{"command": command, "shell": "none"}}}
}
func (f fixture) create() string {
	return str(f.call("session.create", M{"label": "test", "layout": leaf("/bin/cat")}), "block_id")
}
func (f fixture) waitFor(k, substr string) {
	f.t.Helper()
	end := time.Now().Add(4 * time.Second)
	var text string
	for time.Now().Before(end) {
		text = str(f.call("block.method", M{"block_id": k, "method": "format"}), "content")
		if strings.Contains(text, substr) {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	f.t.Fatalf("missing %q in %q", substr, text)
}
func TestPTYAndCapture(t *testing.T) {
	f := setup(t)
	k := f.create()
	f.call("block.method", M{"block_id": k, "method": "write", "args": M{"data": "hello 界\r"}})
	f.waitFor(k, "hello 界")
	f.call(terminal+".resize", M{"block_id": k, "args": M{"rows": 23, "columns": 83}})
	v := f.call(terminal+".size", M{"block_id": k})
	if num(v, "columns", 0) != 83 || num(v, "rows", 0) != 23 {
		t.Fatal(v)
	}
	f.call("saurus.watch", M{"blocks": []string{k}})
	select {
	case raw := <-f.p.out:
		var data M
		json.Unmarshal(raw, &data)
		seq, _ := base64.StdEncoding.DecodeString(str(data, "data"))
		if !strings.Contains(string(seq), "hello") {
			t.Fatalf("replay %q", seq)
		}
	case <-time.After(time.Second):
		t.Fatal("missing replay")
	}
}
func TestLayoutAndFocus(t *testing.T) {
	f := setup(t)
	a := f.create()
	b := str(f.call("session.new_split", M{"anchor_id": a, "direction": "horizontal", "ratio": 0.3, "layout": leaf("/bin/cat")}), "block_id")
	c := str(f.call("session.new_split", M{"anchor_id": b, "direction": "vertical", "layout": leaf("/bin/cat")}), "block_id")
	f.call("session.focus_direction", M{"block_id": c, "direction": "up"})
	f.call("session.zoom_block", M{"block_id": b, "zoom": true})
	view := f.call("session.view", M{})
	w := list(view, "windows")[0].(M)
	if str(w, "focused_block_id") != b || str(w, "zoomed_block_id") != b {
		t.Fatal(w)
	}
	layout := obj(list(w, "layers")[0].(M), "layout")
	layout = obj(layout, "split")
	if num(layout, "ratio", 0) != .3 || str(obj(obj(layout, "after"), "split"), "direction") != "vertical" {
		t.Fatal(layout)
	}
	f.call("session.swap_blocks", M{"block_id": a, "other_block_id": c})
	f.call("session.float_block", M{"block_id": a})
	if len(list(list(f.call("session.view", M{}), "windows")[0].(M), "layers")) != 2 {
		t.Fatal("expected floating layer")
	}
	f.call("block.close", M{"block_id": c, "undo": true})
	f.call("client.undo_close", M{})
	if len(list(f.call("session.list_blocks", M{}), "blocks")) != 3 {
		t.Fatal("lost pane on undo")
	}
	if _, e := f.d.call(f.p, "session.new_split", M{"anchor_id": "block:missing"}); e == nil {
		t.Fatal("accepted invalid target")
	}
	if e := f.d.save(); e != nil {
		t.Fatal(e)
	}
	var state State
	data, err := os.ReadFile(filepath.Join(stateDir(), "state.json"))
	if err != nil || json.Unmarshal(data, &state) != nil || state.Sessions[0].Active != str(w, "window_id") {
		t.Fatalf("saved state: %v", err)
	}
}
func TestStatusLifetime(t *testing.T) {
	b := Block{records: map[string]M{}}
	if !b.status("state=working:progress=65") || !b.status("id=job/a:state=blocked:msg=YXBwcm92ZQ") || b.State != "blocked" || b.Message != "approve" {
		t.Fatal(b.records)
	}
	for _, bad := range []string{"state=done:msg=YQo=", "id=//:state=done", "state=unknown", "state=blocked:msg=!" + "###:id=//"} {
		if b.status(bad) {
			t.Fatal(bad)
		}
	}
	b.status("id=job:state=clear")
	if b.State != "working" {
		t.Fatal(b.State)
	}
	b.status("id=build:state=done")
	b.prompt()
	if b.State != "done" {
		t.Fatal(b.records)
	}
}
func TestProgramStatusFieldsByState(t *testing.T) {
	b := Block{records: map[string]M{}}
	for _, state := range []string{"working", "blocked", "done", "idle", "error"} {
		if !b.status("state=" + state + ":kind=permission:progress=36:msg=dXBkYXRlZA") {
			t.Fatalf("rejected %s", state)
		}
		record := b.statusRecord("")
		active := state == "working" || state == "blocked"
		if (record["kind"] == "permission") != (state == "blocked") ||
			(record["progress"] == 36) != active || (b.Progress != nil) != active || b.Message != "updated" {
			t.Fatalf("unexpected report for %s: %v", state, record)
		}
	}
}

func TestProgramStatusEvents(t *testing.T) {
	b := Block{records: map[string]M{}}
	var reports []M
	emit := func(name string, fields M) {
		fields["session_id"], fields["block_id"], fields["creator_name"] = "test", "pane", terminal
		event := obj(obj(wireEvent("terminal."+name, fields), "payload"), "event")
		reports = append(reports, obj(event, "payload"))
	}
	for _, body := range []string{"state=working:app=codex", "id=child:state=done", "state=done", "state=clear"} {
		if !b.reportStatus(body, emit) {
			t.Fatalf("rejected %s", body)
		}
	}
	if len(reports) != 4 {
		t.Fatal(reports)
	}
	for i, id := range []string{"", "child", ""} {
		p := obj(reports[i], "payload")
		if reports[i]["name"] != "program_status_changed" || p["reason"] != "report" || p["id"] != id || len(p) != 3 {
			t.Fatal(reports[i])
		}
	}
	if obj(obj(reports[0], "payload"), "record")["state"] != "working" ||
		obj(obj(reports[1], "payload"), "record")["effective_app"] != "codex" ||
		obj(obj(reports[2], "payload"), "record")["state"] != "done" {
		t.Fatal(reports)
	}
	clear := obj(reports[3], "payload")
	if reports[3]["name"] != "program_status_removed" || clear["reason"] != "clear" || string(encoded(clear["ids"])) != `["","child"]` {
		t.Fatal(reports[3])
	}
}

func TestLuaBindingsEventsAndReload(t *testing.T) {
	f := setup(t)
	k := f.create()
	script := `
 rex.action{name="write_marker",title="Write Marker",run=function(ctx,args)
   local data=rex.json.decode('{"a":"via-lua"}')
   local b=assert(rex.block(ctx.block_id))
   assert(b:write{data=data.a..args.name.."\r"})
   return {id=b.id,ok=rex.exec({"/bin/echo","x"}).ok}
 end}
 rex.bind("ctrl+cmd+j","write_marker")
 rex.bind("ctrl+space>v","pane.split.right")
 rex.mode("resize",{exclusive=true})
 rex.bind("resize/right","pane.resize",{direction="right"})
 rex.on("window_created",function(ctx,ev)
   assert(rex.session.set_window_label{window_id=ev.window_id,label="seen"})
 end)
 `
	if err := os.WriteFile(configPath(), []byte(script), 0600); err != nil {
		t.Fatal(err)
	}
	f.call("server.config_reload", M{})
	if len(list(f.call("client.keymap", M{}), "bindings")) != 3 {
		t.Fatal("bindings not loaded")
	}
	result := obj(f.call("client.action", M{"action": "write_marker", "args": M{"name": "-test"}, "block_id": k}), "result")
	if str(result, "id") != k || !flag(result, "ok", false) {
		t.Fatal(result)
	}
	f.waitFor(k, "via-lua-test")
	f.call("session.new_window", M{"layout": leaf("/bin/cat")})
	end := time.Now().Add(2 * time.Second)
	for str(list(f.call("session.view", M{}), "windows")[1].(M), "label") != "seen" {
		if time.Now().After(end) {
			t.Fatal("event handler didn't set label")
		}
		time.Sleep(5 * time.Millisecond)
	}
	os.WriteFile(configPath(), []byte("error('bad config')"), 0600)
	if _, err := f.d.call(f.p, "server.config_reload", M{}); err == nil {
		t.Fatal("accepted broken config")
	}
	if len(list(f.call("client.keymap", M{"server_actions": "configured"}), "actions")) != 1 {
		t.Fatal("reload lost known-good config")
	}
}
func TestRapidInput(t *testing.T) {
	f := setup(t)
	k := f.create()
	f.d.Lock()
	sid := f.d.blocks[k].Session
	f.d.Unlock()
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	dialer := websocket.Dialer{Subprotocols: []string{"rex.control.v1"}}
	conn, e := handshake(dialer, "ws"+strings.TrimPrefix(srv.URL, "http")+"/api/control", nil)
	if e != nil {
		t.Fatal(e)
	}
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(4 * time.Second))
	if _, err := rpc(conn, "session.attach", M{"session_id": sid}); err != nil {
		t.Fatal(err)
	}
	line := "0123456789 • Saurus • history check 界 abcdefghijklmnopqrstuvwxyz"
	data := []byte(strings.Repeat(line+"\r", 5))
	for i, v := range data {
		encodedByte := base64.StdEncoding.EncodeToString([]byte{v})
		if e := conn.WriteJSON(M{"id": i + 1, "type": "request", "method": "block.method", "payload": M{"session_id": sid, "block_id": k, "method": "write", "args": M{"base64": encodedByte}}}); e != nil {
			t.Fatal(e)
		}
	}
	for i := range data {
		var msg M
		if e := conn.ReadJSON(&msg); e != nil || msg["error"] != nil || int(num(msg, "id", -1)) != i+1 {
			t.Fatal(i, e, msg)
		}
	}
	f.waitFor(k, line)
}

func TestBinaryChannel(t *testing.T) {
	f := setup(t)
	k := f.create()
	f.d.Lock()
	sid := f.d.blocks[k].Session
	buf := f.d.blocks[k].ghost.render(3)
	f.d.Unlock()
	if buf == nil {
		t.Skip("requires -tags ghostty")
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/data", f.d.data)
	mux.HandleFunc("/api/control", f.d.control)
	srv := httptest.NewServer(mux)
	defer srv.Close()
	connect := func(path, proto string) *websocket.Conn {
		d := websocket.Dialer{Subprotocols: []string{proto}}
		conn, _, err := d.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+path, nil)
		if err != nil {
			t.Fatal(err)
		}
		conn.SetReadDeadline(time.Now().Add(4 * time.Second))
		return conn
	}
	ctrl := connect("/api/control", "rex.control.v1")
	defer ctrl.Close()
	ctrl.WriteJSON(M{"type": "hello", "api_revision": 41})
	var response M
	if e := ctrl.ReadJSON(&response); e != nil || str(response, "type") != "welcome" {
		t.Fatal(e, response)
	}
	if _, err := rpc(ctrl, "session.attach", M{"session_id": sid}); err != nil {
		t.Fatal(err)
	}
	reply, e := rpc(ctrl, "data.connect", M{"session_id": sid, "block_id": k, "subprotocol": dataProtocol, "data_ref_id": "terminal"})
	if e != nil {
		t.Fatal(e)
	}
	ticket, e := base64.RawURLEncoding.DecodeString(str(reply, "ticket"))
	if e != nil || len(ticket) != 16 {
		t.Fatal(e)
	}
	open := func() *websocket.Conn {
		conn := connect("/api/data", dataProtocol)
		conn.WriteMessage(websocket.BinaryMessage, append([]byte{1}, ticket...))
		return conn
	}
	stream := open()
	defer stream.Close()
	read := func(c *websocket.Conn) []byte {
		typ, data, e := c.ReadMessage()
		if e != nil || typ != websocket.BinaryMessage {
			t.Fatal(e)
		}
		return data
	}
	if hello := read(stream); len(hello) != 32 || hello[0] != 0x81 {
		t.Fatal(hello)
	}
	if snap := read(stream); !strings.HasPrefix(string(snap), "GHOSTSNP") {
		t.Fatal("invalid snapshot")
	}
	replay := open()
	defer replay.Close()
	if read(replay)[0] != 0x82 {
		t.Fatal("ticket reused")
	}
	if _, e = rpc(ctrl, terminal+".write", M{"session_id": sid, "block_id": k, "args": M{"data": "live-output\r"}}); e != nil {
		t.Fatal(e)
	}
	all := ""
	for !strings.Contains(all, "live-output") {
		all += string(read(stream))
	}
}

func TestRemoteControlPreference(t *testing.T) {
	f := setup(t)
	f.call("saurus.subscribe", M{"label": "desk", "remote_control": false})
	<-f.p.out
	guest := &Peer{ID: "client:control"}
	args := M{"client_id": f.p.ID, "action": "client.quick_terminal.toggle"}
	if _, err := f.d.call(guest, "client.perform", args); err == nil {
		t.Fatal("desktop did not reject the external action")
	}
	if len(f.p.out) != 0 {
		t.Fatal("rejected action was queued")
	}
	f.call("client.perform", args)
	<-f.p.out
	f.call("saurus.control", M{"enabled": true})
	if _, err := f.d.call(guest, "client.perform", args); err != nil {
		t.Fatal(err)
	}
	var action M
	if err := json.Unmarshal(<-f.p.out, &action); err != nil || !flag(action, "external", false) {
		t.Fatalf("missing origin %v", action)
	}
}
