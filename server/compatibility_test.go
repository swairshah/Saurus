package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestDesktopSessionMembership(t *testing.T) {
	f := setup(t)
	app := &Peer{ID: id("client"), joined: time.Now(), out: make(chan []byte, 100), done: make(chan struct{})}
	f.d.Lock()
	f.d.peers[app.ID] = app
	f.d.Unlock()
	defer close(app.done)
	first := str(f.call("session.create", M{"label": "first"}), "session_id")
	desktop := fixture{t, f.d, app}
	desktop.call("saurus.subscribe", M{"label": "Mac"})
	check := func(ids ...string) {
		t.Helper()
		slices.Sort(ids)
		listed := findRow(f.call("client.list", M{}), "clients", "client_id", app.ID)
		inspected := obj(f.call("client.inspect", M{"client_id": app.ID}), "client")
		for _, row := range []M{listed, inspected} {
			if row == nil || len(ids) == 0 && row["session_ids"] != nil ||
				len(ids) > 0 && string(encoded(row["session_ids"])) != string(encoded(ids)) {
				t.Fatalf("expected sessions %v, got %v", ids, row)
			}
		}
		for _, sid := range ids {
			scoped := findRow(f.call("session.list_clients", M{"session_id": sid}), "clients", "client_id", app.ID)
			if scoped == nil || scoped["session_ids"] != nil {
				t.Fatalf("unexpected session client %v", scoped)
			}
		}
	}
	check(first)
	second := str(f.call("session.create", M{"label": "second"}), "session_id")
	check(first, second)
	f.d.Lock()
	f.d.disconnect(app, true, time.Now())
	if len(f.d.lost[app.ID].attached) != 0 {
		t.Error("a desktop subscription granted explicit control attachments")
	}
	f.d.Unlock()
	check(first, second)
	f.call("session.destroy", M{"session_id": first})
	f.call("session.create", M{"label": "while offline"})
	check(second)
	f.call("session.destroy", M{"session_id": second})
	check()
}

func TestRetryAndBootstrap(t *testing.T) {
	f := setup(t)
	req := M{"idempotency_key": "local-1", "initial_windows": []M{{"layout": leaf("/bin/cat")}}}
	s := f.call("session.create", req)
	if str(f.call("session.create", req), "session_id") != str(s, "session_id") || len(list(f.call("session.list", M{}), "sessions")) != 1 {
		t.Fatal("duplicate session after retry")
	}
	k := str(s, "block_id")
	right := f.call("session.new_split", M{"anchor_id": k, "layout": leaf("/bin/cat"), "idempotency_key": "local-1"})
	if str(right, "block_id") == k {
		t.Fatal("key shared across methods")
	}
	ids := []string{id("session"), str(s, "session_id"), str(s, "session_id")}
	boot := f.call("session.bootstrap", M{"event_scope": "all", "attach_session_ids": ids, "data_tickets": []M{{"data_ref_id": "terminal", "creator_name": terminal}}})
	if len(list(boot, "attached_sessions")) != 1 || len(list(boot, "data_tickets")) != 2 {
		t.Fatal("missing or duplicate bootstrap data")
	}
	if selected, ok := boot["selected_session"]; !ok || selected != nil {
		t.Fatal("explicit attachment list unexpectedly selected a session")
	}
	window := list(obj(asMaps(boot, "attached_sessions")[0], "view"), "windows")[0].(M)
	if str(window, "focused_block_id") != k {
		t.Fatal("split default changed focus")
	}
	f.call("session.create", M{"label": "empty"})
	if len(list(f.call("session.view", M{}), "windows")) != 0 {
		t.Fatal("created a shell for empty session")
	}
}

func TestBootstrapReservesAllWindowTicketsTogether(t *testing.T) {
	f := setup(t)
	window := M{"layout": leaf("/bin/cat")}
	info := f.call("session.create", M{"initial_windows": []M{window, window}})
	windows := asMaps(info, "initial_windows")
	first := list(windows[0], "block_ids")[0].(string)
	second := list(windows[1], "block_ids")[0].(string)
	req := M{"creator_name": terminal, "data_ref_id": "terminal", "subprotocol": dataProtocol}
	params := M{"event_scope": "session", "data_tickets": []any{req, req}}

	f.d.Lock()
	defer f.d.Unlock()
	f.d.tickets = map[string]ticket{}
	held := ticket{owner: f.p, block: f.d.blocks[first], expires: time.Now().Add(time.Minute)}
	for i := range maxOutstandingTickets - 1 {
		f.d.tickets[fmt.Sprint(i)] = held
	}
	if _, err := f.d.bootstrap(f.p, params); err == nil || len(f.d.tickets) != maxOutstandingTickets-1 {
		t.Fatal("under capacity pressure bootstrap must not leave a partial batch")
	}
	held.expires = time.Now().Add(-time.Second)
	f.d.tickets["0"] = held
	result, err := f.d.bootstrap(f.p, params)
	if err != nil {
		t.Fatal(err)
	}
	tickets := result.(M)["data_tickets"].([]M)
	if len(tickets) != 2 || len(f.d.tickets) != maxOutstandingTickets {
		t.Fatal("expected a ticket for each of two windows after expiry")
	}
	for i, bid := range []string{first, second} {
		key, err := base64.RawURLEncoding.DecodeString(str(tickets[i], "ticket"))
		entry := f.d.tickets[string(key)]
		if err != nil || entry.terminal == nil || entry.terminal.clientID != f.p.ID || entry.terminal.blockID != bid || tickets[i]["block_id"] != bid {
			t.Fatalf("misrouted ticket for %s", bid)
		}
	}
}

func TestUndoPreservesLayout(t *testing.T) {
	f := setup(t)
	k := f.create()
	v := f.call("session.new_split", M{"anchor_id": k, "layout": leaf("/bin/cat"), "side": "before", "ratio": .3, "direction": "vertical"})
	a := str(v, "block_id")
	f.call("session.new_split", M{"anchor_id": k, "layout": leaf("/bin/cat"), "ratio": .6})
	layout := func() string {
		w := list(f.call("session.view", M{}), "windows")[0].(M)
		return string(encoded(list(w, "layers")[0].(M)["layout"]))
	}
	want := layout()
	f.call("block.close", M{"block_id": a, "undoable": true})
	undo := f.call("client.undo_close", M{})
	if layout() != want || str(undo, "block_id") != a {
		t.Fatalf("%s vs %s", layout(), want)
	}
	f.call("session.float_block", M{"block_id": a})
	f.call("block.close", M{"block_id": a, "undoable": true})
	f.call("client.undo_close", M{})
	if len(list(list(f.call("session.view", M{}), "windows")[0].(M), "layers")) != 2 {
		t.Fatal("floating layer not restored")
	}
}

func TestOwnershipAndDetached(t *testing.T) {
	f := setup(t)
	a := f.create()
	b := str(f.call("session.new_block", M{"options": obj(obj(leaf("/bin/cat"), "block"), "options")}), "block_id")
	f.call("session.move_block", M{"block_id": b, "anchor_block_id": a})
	f.call("session.detach_block", M{"block_id": b})
	if str(obj(f.call("session.describe_block", M{"block_id": b}), "block"), "placement") != "detached" {
		t.Fatal("did not detach")
	}
	f.call("session.own_block", M{"block_ids": []string{b}})
	g := fixture{t, f.d, &Peer{ID: "client:other"}}
	g.call("session.own_block", M{"block_ids": []string{b}, "mode": "request"})
	before := g.call(terminal+".size", M{"block_id": b})
	reply := g.call(terminal+".resize", M{"block_id": b, "args": M{"columns": 81, "rows": 29}})
	after := g.call(terminal+".size", M{"block_id": b})
	if len(reply) != 0 || after["columns"] != before["columns"] || after["rows"] != before["rows"] || after["owner"] != f.p.ID {
		t.Fatal("non-owner resized or received unexpected fields", before, reply, after)
	}
	f.call("session.disown_block", M{"block_ids": []string{b}})
	size := g.call(terminal+".size", M{"block_id": b})
	if str(size, "owner") != g.p.ID || num(size, "columns", 0) != 81 {
		t.Fatal(size)
	}
}

func TestCapturePages(t *testing.T) {
	f := setup(t)
	k := f.create()
	f.call(terminal+".write", M{"block_id": k, "args": M{"data": "界🐾\t\"<stuff> END\r"}})
	f.waitFor(k, "END")
	format := func(n int) M { return f.call(terminal+".format", M{"block_id": k, "args": M{"max_bytes": n}}) }
	full := str(format(0), "content")
	first := format(9)
	text := str(first, "content")
	if flag(first, "eof", false) {
		t.Fatal(first)
	}
	for len(text) < len(full) {
		next := f.call(terminal+".blob_read", M{"block_id": k, "args": M{"id": first["id"], "offset": len(text), "max_bytes": 9}})
		if n := len(encoded(next["data"])) - 2; n > 9 || n == 0 {
			t.Fatal(n)
		}
		text += str(next, "data")
	}
	if text != full {
		t.Fatalf("fragmented UTF-8 %q vs %q", text, full)
	}
}

func TestScriptWaitTimersAndKey(t *testing.T) {
	f := setup(t)
	k := f.create()
	script := `
 local hits=0
 rex.every(0.001,function(t) hits=hits+1 end)
 rex.after(0.01,function(t) assert(rex.session.set_block_label{block_id=rex.block_id,label="timer"}) end)
 local ev,ctx=rex.wait("block_label_changed",{block_id=assert(rex.block())},1)
 assert(ev and ev.label=="timer" and hits>0)
 rex.stop(0)
 `
	if num(f.call("lua.run", M{"script": script, "block_id": k}), "exit_code", -1) != 0 {
		t.Fatal("script didn't stop")
	}
	f.call("client.set_script", M{"scripts": []M{{"source": `rex.bind("ctrl+k",function(c,e) assert(e.keybinding=="ctrl+k");assert(rex.session.set_block_label{block_id=c.block_id,label="key"});return true end)`}}})
	f.call("client.key", M{"block_id": k, "key": M{"action": "press", "key": "key_k", "mods": "ctrl"}})
	if str(obj(f.call("session.describe_block", M{"block_id": k}), "block"), "label") != "key" {
		t.Fatal("client script ignored")
	}
}

func TestScriptInvokeAndPrompts(t *testing.T) {
	f := setup(t)
	f.create()
	script := `rex.action{name="ask",title="Ask",args={x="integer"},run=function(ctx,a)
 local input=assert(rex.ui.input{title="Name"})
 rex.client.queue("pane.zoom")
 return input..a.x
 end}`
	os.WriteFile(configPath(), []byte(script), 0600)
	f.call("server.config_reload", M{})
	if _, e := f.d.call(f.p, "client.action", M{"action": "ask", "args": M{"x": "bad"}}); e == nil {
		t.Fatal("accepted invalid type")
	}
	f.d.Lock()
	f.p.gui = true
	f.d.Unlock()
	done := make(chan string, 1)
	go func() {
		v, e := f.d.call(f.p, "lua.run", M{"script": `return assert(rex.invoke("ask",{x=3}))`})
		if e != nil {
			done <- e.Error()
			return
		}
		done <- string(encoded(v))
	}()
	select {
	case msg := <-f.p.out:
		var args M
		if err := json.Unmarshal(msg, &args); err != nil || str(args, "kind") != "input" {
			t.Fatalf("%s", msg)
		}
		f.call("client.reply", M{"request_id": args["request_id"], "value": "hello"})
	case <-time.After(time.Second):
		t.Fatal("missing input request")
	}
	select {
	case v := <-done:
		if !strings.Contains(v, "hello3") {
			t.Fatal(v)
		}
	case <-time.After(time.Second):
		t.Fatal("action never completed")
	}
	if msg := <-f.p.out; !strings.Contains(string(msg), "pane.zoom") {
		t.Fatal("missing client action")
	}
}

func TestSignedResume(t *testing.T) {
	token := newToken()
	now := time.Now().Unix()
	encode := func(s string) string { return base64.RawStdEncoding.EncodeToString([]byte(s)) }
	argv := []string{"codex", "resume", "00112233-abcd-5678-a123-112233445566"}
	raw := fmt.Sprintf("pid=123:time=%d:argv=%s,%s,%s", now, encode(argv[0]), encode(argv[1]), encode(argv[2]))
	body := fmt.Sprintf("%s:mac=%x", raw, sha256.Sum256([]byte(raw+":"+token)))
	allowed := func(rec *Resume, settings M) bool {
		r := &Runtime{}
		for key, v := range settings {
			r.resume.assign(key, "test", v)
		}
		r.finishSettings()
		for _, entry := range r.resume.active {
			rule := obj(entry, "rule")
			if slices.Contains(resumeWords(list(rule, "command")[0]), rec.Argv[0]) && ruleDirectory(rule, rec.Cwd) {
				_, why := reportCommand(rule, rec.Argv, rec.Argv, rec.Cwd)
				return why == ""
			}
		}
		return false
	}
	r := parseReport(body, token, now)
	if r == nil || !allowed(r, M{}) {
		t.Fatal("valid report rejected")
	}
	if parseReport(body, newToken(), now) != nil || parseReport(body, token, now+61) != nil || parseReport(strings.Replace(body, "123", "124", 1), token, now) != nil {
		t.Fatal("invalid report accepted")
	}
	r.Cwd = t.TempDir()
	if allowed(r, M{"resume.trust.codex": false}) || allowed(r, M{"resume.trust.codex.dir": filepath.Join(r.Cwd, "missing")}) {
		t.Fatal("ignored restrictions")
	}
	r.Argv[2] = "--unsafe"
	if allowed(r, M{}) {
		t.Fatal("accepted untrusted argument")
	}
}

func TestDesktopWatchMeasurements(t *testing.T) {
	f := setup(t)
	a := f.create()
	b := str(f.call("session.new_split", M{"anchor_id": a, "layout": leaf("/bin/cat")}), "block_id")
	f.call("saurus.subscribe", M{})
	state := f.call("saurus.state", M{})
	if !flag(state, "sizes_on_watch", false) {
		t.Fatal("desktop cannot discover measured watches")
	}
	if state["terminal_replies"] != supportsTerminalReplies {
		t.Fatal("desktop must only delegate terminal queries to a capable server")
	}
	grid := func(cols float64) M {
		return M{"cols": cols, "rows": 29.0, "cell_width_px": 10.0, "cell_height_px": 19.0}
	}
	size := func(id string) M { return f.call(terminal+".size", M{"block_id": id}) }
	args := M{"blocks": []any{a, b}, "sizes": M{a: grid(62), b: grid(0)}}
	if _, err := f.d.call(f.p, "saurus.watch", args); err == nil || num(size(a), "columns", 0) != 80 || str(size(a), "owner") != "" {
		t.Fatal("invalid split changed a sibling")
	}
	args["blocks"] = []any{a}
	obj(args, "sizes")[b] = grid(66)
	f.call("saurus.watch", args)
	if num(size(a), "columns", 0) != 62 || num(size(a), "cell_height_px", 0) != 19 || num(size(b), "columns", 0) != 80 {
		t.Fatal("measurement escaped the watch", size(a), size(b))
	}
	obj(args, "sizes")[a] = M{"cols": 61, "rows": 30, "cell_width_px": 0, "cell_height_px": 0}
	f.call("saurus.watch", args)
	if num(size(a), "columns", 0) != 61 || num(size(a), "cell_width_px", 0) != 10 || num(size(a), "cell_height_px", 0) != 19 {
		t.Fatal("provisional metrics erased the measured cells", size(a))
	}
	g := fixture{t, f.d, &Peer{ID: "client:spectator", Info: M{}, watch: map[string]*Block{}, out: make(chan []byte, 100)}}
	g.call("saurus.subscribe", M{})
	g.call("saurus.watch", M{"blocks": []string{a}, "interactive": a, "sizes": M{a: grid(83)}})
	if str(size(a), "owner") != f.p.ID || num(size(a), "columns", 0) != 61 {
		t.Fatal("a second viewer resized the shell", size(a))
	}
	f.call("saurus.watch", M{})
	if str(size(a), "owner") != g.p.ID || num(size(a), "columns", 0) != 83 {
		t.Fatal("viewer lost the grid on handoff", size(a))
	}
}

func TestDesktopSelectSharedTab(t *testing.T) {
	f := setup(t)
	a := f.create()
	b := str(f.call("session.new_split", M{"anchor_id": a, "layout": leaf("/bin/cat")}), "block_id")
	other := str(f.call("session.create", M{"label": "other", "layout": leaf("/bin/cat")}), "block_id")
	sid := f.d.blocks[a].Session
	g := fixture{t, f.d, &Peer{ID: "client:viewer", Info: M{}, watch: map[string]*Block{}, out: make(chan []byte, 100)}}
	f.call("saurus.subscribe", M{})
	g.call("saurus.subscribe", M{})
	panes := []any{a, b, other}
	f.call("saurus.watch", M{"blocks": panes})
	grid := func(cols float64) M {
		return M{"cols": cols, "rows": 31.0, "cell_width_px": 9.0, "cell_height_px": 20.0}
	}
	watch := M{"blocks": panes, "prefetch_session_id": sid, "interactive": a,
		"sizes": M{a: grid(71), other: grid(112)}}
	check := func(bid, owner string, cols int) {
		t.Helper()
		if pane := f.d.blocks[bid]; pane.Owner != owner || pane.Cols != cols {
			t.Fatalf("block %s: expected %s at %d, got %s at %d", bid, owner, cols, pane.Owner, pane.Cols)
		}
	}
	// Opening a viewer and reactivating it preserve the other client's shell.
	g.call("saurus.watch", watch)
	check(a, f.p.ID, 80)
	// Only measured panes in this session can take the grid.
	watch["take_blocks"] = panes
	delete(watch, "sizes")
	g.call("saurus.watch", watch)
	check(a, g.p.ID, 71)
	check(b, f.p.ID, 80)
	check(other, f.p.ID, 80)
	watch["sizes"] = M{b: grid(72)}
	watch["take_blocks"] = []any{b}
	g.call("saurus.watch", watch)
	check(b, g.p.ID, 72)
	g.call("saurus.watch", M{})
	check(a, f.p.ID, 71)
	check(b, f.p.ID, 72)
}

func TestDesktopHandOff(t *testing.T) {
	f := setup(t)
	a := f.create()
	f.call("saurus.subscribe", M{"label": "first"})
	g := fixture{t, f.d, &Peer{ID: "client:other", Info: M{}, watch: map[string]*Block{}, out: make(chan []byte, 100)}}
	g.call("saurus.subscribe", M{"label": "second"})
	watch := M{"blocks": []string{a}}
	f.call("saurus.watch", watch)
	g.call("saurus.watch", watch)
	g.call("saurus.watch", watch)
	g.call(terminal+".resize", M{"block_id": a, "args": M{"columns": 93, "rows": 27, "cell_width_px": 11, "cell_height_px": 21}})
	size := func() M { return f.call(terminal+".size", M{"block_id": a}) }
	if str(size(), "owner") != f.p.ID || num(size(), "columns", 0) != 80 || num(size(), "cell_width_px", 0) != 8 || len(asMaps(size(), "desired")) != 1 {
		t.Fatal(size())
	}
	f.call("saurus.watch", M{})
	if str(size(), "owner") != g.p.ID || num(size(), "columns", 0) != 93 || num(size(), "cell_width_px", 0) != 11 || num(size(), "cell_height_px", 0) != 21 {
		t.Fatal(size())
	}
	f.call("saurus.watch", watch)
	f.call("saurus.watch", M{})
	g.call("saurus.watch", M{})
	if str(size(), "owner") != "" {
		t.Fatal("stale waiter")
	}
}

func TestSessionClaimsAll(t *testing.T) {
	f := setup(t)
	a := f.create()
	b := str(f.call("session.new_block", M{"options": obj(obj(leaf("/bin/cat"), "block"), "options")}), "block_id")
	claims := asMaps(f.call("session.own_block", M{}), "blocks")
	if len(claims) != 2 {
		t.Fatal(claims)
	}
	for _, id := range []string{a, b} {
		if str(f.call(terminal+".size", M{"block_id": id}), "owner") != f.p.ID {
			t.Fatal(id)
		}
	}
	for i := 0; i < 2; i++ {
		released := asMaps(f.call("session.disown_block", M{}), "blocks")
		if len(released) != 2 || released[0]["owner"] != nil || released[1]["owner"] != nil {
			t.Fatal(released)
		}
	}
	if len(asMaps(f.call("session.own_block", M{"block_ids": []string{a, a}}), "blocks")) != 1 {
		t.Fatal("duplicated ownership")
	}
}

func TestOnboardingOwnershipFollowsAttachedClient(t *testing.T) {
	f := setup(t)
	created := f.call("session.create", M{"layout": layoutLeaf()})
	sid, first := str(created, "session_id"), str(created, "block_id")
	f.call("session.attach", M{"session_id": sid})
	second := str(f.call("session.new_split", M{"anchor_id": first, "layout": layoutLeaf()}), "block_id")
	third := str(f.call("session.new_block", M{"session_id": sid, "flavor": onboarding + ".onboarding"}), "block_id")
	ids := []string{first, second, third}
	check := func(want ...string) {
		t.Helper()
		for i, id := range ids {
			if b := f.d.blocks[id]; b == nil || b.Owner != want[i] {
				t.Fatalf("pane %s wanted owner %q, got %v", id, want[i], b)
			}
		}
	}
	check("", f.p.ID, f.p.ID)
	f.call("session.own_block", M{"session_id": sid, "block_ids": []string{first}})
	check(f.p.ID, f.p.ID, f.p.ID)
	other := fixture{t, f.d, &Peer{ID: "client:other"}}
	other.call("session.attach", M{"session_id": sid})
	r := other.call("session.own_block", M{"session_id": sid, "mode": "request"})
	if len(list(r, "blocks")) != 3 {
		t.Fatalf("wrong number of panes: %v", r)
	}
	check(f.p.ID, f.p.ID, f.p.ID)
	f.call("session.detach", M{"session_id": sid})
	check(other.p.ID, other.p.ID, other.p.ID)
	other.call("session.disown_block", M{"session_id": sid})
	check("", "", "")
}

func TestDesktopSessionPresence(t *testing.T) {
	f := setup(t)
	sid := str(f.call("session.create", M{"label": "lab"}), "session_id")
	f.call("session.attach_all", M{"event_scope": "all"})
	newApp := func(pid int) *Peer {
		return &Peer{ID: id("client"), joined: time.Now().UTC().Add(-time.Minute), local: M{"pid": pid},
			Info: M{"name": "Saurus", "kind": "app"}, revision: 41, out: make(chan []byte, 32)}
	}
	app := newApp(11)
	token := app.issueReconnectToken()
	f.d.Lock()
	f.d.peers[app.ID] = app
	f.d.Unlock()
	desktop := fixture{t, f.d, app}
	expect := func(names ...string) []M {
		t.Helper()
		var events []M
		var got []string
		for len(f.p.out) != 0 {
			var packet M
			if err := json.Unmarshal(<-f.p.out, &packet); err != nil {
				t.Fatal(err)
			}
			event := obj(packet, "payload")
			if event["type"] == "session_event" {
				if obj(event, "payload")["session_id"] != sid {
					t.Fatal("wrong session", event)
				}
				event = obj(obj(event, "payload"), "event")
			}
			got = append(got, str(event, "type"))
			events = append(events, obj(event, "payload"))
		}
		if !slices.Equal(names, got) {
			t.Fatalf("expected %v, received %v", names, got)
		}
		return events
	}
	desktop.call("saurus.subscribe", M{"label": "Lab"})
	events := expect("client_changed", "client_connected")
	first := events[1]
	if first["client_id"] != app.ID || first["connected_at"] == nil ||
		obj(events[0], "client")["session_ids"] != nil || len(app.attached) != 0 || len(app.out) != 1 {
		t.Fatal("invalid initial subscription", events)
	}
	check := func(state string) {
		t.Helper()
		client := findRow(f.call("client.list", M{"session_id": sid}), "clients", "client_id", app.ID)
		row := findRow(f.call("session.list_clients", M{"session_id": sid}), "clients", "client_id", app.ID)
		if row["connected_at"] != first["connected_at"] || row["connected_at"] == client["connected_at"] ||
			row["connection_state"] != state || num(obj(row, "principal"), "pid", 0) != 11 {
			t.Fatal("participant did not retain its own join time and identity", row, client)
		}
	}
	check("connected")
	desktop.call("saurus.subscribe", M{"label": "Lab"})
	desktop.call("session.attach", M{"session_id": sid})
	desktop.call("session.detach", M{"session_id": sid})
	expect()
	check("connected")
	now := time.Now().UTC()
	f.d.Lock()
	f.d.disconnect(app, true, now)
	f.d.Unlock()
	lost := expect("client_connection_changed")[0]
	if lost["connection_state"] != "lost" || lost["connection_lost_at"] == nil {
		t.Fatal(lost)
	}
	check("lost")
	next := newApp(22)
	f.d.Lock()
	old := f.d.resume(next, token, now)
	if old == nil {
		f.d.Unlock()
		t.Fatal("could not restore desktop")
	}
	f.d.peers[next.ID] = next
	f.d.restorePeer(next, old)
	f.d.Unlock()
	if next.gui || next.attached[sid] || next.identity()["pid"] != 22 {
		t.Fatal("restoring presence changed the authenticated socket or restored access")
	}
	recovered := expect("client_connection_changed", "client_changed")
	if recovered[0]["connection_state"] != "connected" || len(list(obj(recovered[1], "client"), "session_ids")) != 1 {
		t.Fatal(recovered)
	}
	check("connected")
	desktop.p = next
	desktop.call("saurus.subscribe", M{"label": "Lab"})
	expect("client_changed")
	f.d.Lock()
	f.d.disconnect(next, true, now)
	f.d.expireClients(now.Add(reconnectWindow))
	f.d.Unlock()
	expect("client_connection_changed", "client_disconnected", "client_left")
	if len(asMaps(f.call("session.list_clients", M{"session_id": sid}), "clients")) != 0 {
		t.Fatal("expired desktop remained in the session")
	}
}
