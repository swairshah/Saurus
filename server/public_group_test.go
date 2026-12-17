package main

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func testSocketPair(t *testing.T, protocol string) (*websocket.Conn, *websocket.Conn) {
	t.Helper()
	peers := make(chan *websocket.Conn, 1)
	upgrader := websocket.Upgrader{Subprotocols: []string{protocol}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		peer, err := upgrader.Upgrade(w, req, nil)
		if err != nil {
			t.Error(err)
			return
		}
		peers <- peer
	}))
	t.Cleanup(srv.Close)
	dial := websocket.Dialer{Subprotocols: []string{protocol}}
	c, _, err := dial.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	peer := <-peers
	peer.SetReadDeadline(time.Now().Add(4 * time.Second))
	t.Cleanup(func() { c.Close(); peer.Close() })
	return c, peer
}

// The peer withholds all control replies until it has all requests. It
// likewise waits to greet either pane until both tickets have arrived.
func TestTerminalGroupIndependentGreetings(t *testing.T) {
	control, server := testSocketPair(t, "rex.control.v1")
	r := publicConnection(control, "")
	var group []*terminalOpen
	var data []*websocket.Conn
	for _, name := range []string{"1", "2", "closed"} {
		c, peer := testSocketPair(t, dataProtocol)
		dial := &terminalDial{ready: make(chan *websocket.Conn, 1), cancel: func() {}}
		dial.ready <- c
		data = append(data, peer)
		group = append(group, &terminalOpen{sid: "main", bid: name, dial: dial})
	}
	done := make(chan error, 1)
	go func() { done <- r.openGroup(group) }()
	replies := []M{}
	for i, o := range group {
		var request M
		if err := server.ReadJSON(&request); err != nil {
			t.Fatal(err)
		}
		if str(obj(request, "payload"), "block_id") != o.bid {
			t.Fatal("unexpected pane", request)
		}
		reply := M{"type": "response", "id": request["id"]}
		if o.bid == "closed" {
			reply["error"] = M{"code": "not_found", "message": "pane closed"}
		} else {
			reply["payload"] = M{"ticket": base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{byte(i + 1)}, 16))}
		}
		replies = append(replies, reply)
	}
	for i := len(replies) - 1; i >= 0; i-- {
		if err := server.WriteJSON(replies[i]); err != nil {
			t.Fatal(err)
		}
	}
	for i, peer := range data[:2] {
		kind, got, err := peer.ReadMessage()
		if err != nil || kind != websocket.BinaryMessage || !bytes.Equal(got, append([]byte{1}, bytes.Repeat([]byte{byte(i + 1)}, 16)...)) {
			t.Fatalf("ticket for pane %d got %x, %v", i, got, err)
		}
	}
	for i, peer := range data[:2] {
		welcome := make([]byte, 32)
		welcome[0] = 0x81
		binary.LittleEndian.PutUint64(welcome[24:], uint64(i+1))
		if err := peer.WriteMessage(websocket.BinaryMessage, welcome); err != nil {
			t.Fatal(err)
		}
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	for i, o := range group[:2] {
		if o.err != nil || o.stream == nil || !bytes.Equal(o.stream.filter.prefix, []byte("\x1b_rex1;"+o.bid+";")) {
			t.Fatalf("pane %d lost its connection or nonce, %v", i, o.err)
		}
	}
	if group[2].err == nil || group[2].stream != nil {
		t.Fatal("accepted a rejected ticket")
	}
}

func TestPendingSplitGreetingCleanup(t *testing.T) {
	var r publicClient
	var batch controlBatch
	var group []*terminalOpen
	var displays []*terminalStream
	for _, bid := range []string{"first", "removed"} {
		stream := &terminalStream{}
		displays = append(displays, stream)
		opening := make(chan *terminalStream, 1)
		opening <- stream
		group = append(group, &terminalOpen{
			sid: "main", bid: bid, mode: "request", opening: opening,
			dial: &terminalDial{cancel: func() {}}, ticket: &controlQuery{},
		})
	}
	r.queueGroup(&batch, group)
	if len(batch) != 2 || batch[0].method != "session.own_block" || batch[1].method != "session.own_block" {
		t.Fatalf("requested another ticket during mount: %v", batch)
	}
	// The second pane disappeared before the server could grant ownership.
	group[1].err = websocket.ErrCloseSent
	r.greetGroup(group)
	if group[0].stream != displays[0] || !displays[0].measuring || displays[0].closed {
		t.Fatal("lost the pending display for the visible pane")
	}
	if group[1].stream != nil || !displays[1].closed || group[0].opening != nil || group[1].opening != nil {
		t.Fatal("retained a late greeting after mount")
	}
}

// Hold every reply until the full first mount arrives. A shared shell
// keeps its owner. Only a shared full-screen app needs a second claim.
func TestFirstInteractiveMount(t *testing.T) {
	for _, tc := range []struct {
		screen, owner string
		take          bool
	}{
		{"primary", "me", false}, {"primary", "other", false},
		{"alternate", "me", false}, {"alternate", "other", true},
		{"alternate", "", true},
	} {
		t.Run(tc.screen+"/"+tc.owner, func(t *testing.T) {
			control, peer := testSocketPair(t, controlProtocol)
			sid, bid := "session:test", "block:test"
			d := &publicDesktop{publicClient: publicConnection(control, ""), clientID: "me",
				sizes: map[string]terminalSizeRequest{}, details: map[string]M{bid: {}}}
			d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{M{"block_id": bid}}}}}}}
			done := make(chan error, 1)
			go func() {
				if _, err := d.prepareTab(M{"block_id": bid}, false); err != nil {
					done <- err
					return
				}
				// Supply a pending dial without touching any real server socket.
				d.upgrade = &terminalDial{cancel: func() {}}
				d.prepared, d.preparedAt = bid, time.Now()
				_, pending, err := d.watch(M{"blocks": []any{bid}, "interactive": bid,
					"sizes": M{bid: M{"cols": 87.0, "rows": 31.0, "cell_width_px": 9.0, "cell_height_px": 18.0}}})
				if err == nil && (pending == nil || !pending.greeting || pending.restoringSession(bid) != sid) {
					t.Error("terminal should be ready for input before its data greeting")
				}
				done <- err
			}()
			read := func() M {
				t.Helper()
				var req M
				if err := peer.ReadJSON(&req); err != nil {
					t.Fatalf("missing request: %v", err)
				}
				return req
			}
			reply := func(req, payload M) {
				t.Helper()
				if err := peer.WriteJSON(M{"type": "response", "id": req["id"], "payload": payload}); err != nil {
					t.Fatal(err)
				}
			}
			requests := map[string]M{}
			for range 4 {
				req := read()
				p := obj(req, "payload")
				requests[first(str(p, "method"), str(req, "method"))] = req
			}
			claim := requests["session.own_block"]
			if requests["modes"] == nil || requests["resize"] == nil || requests["data.connect"] == nil ||
				str(obj(claim, "payload"), "mode") != "request" {
				t.Fatalf("invalid initial batch: %v", requests)
			}
			reply(claim, M{"blocks": []M{{"block_id": bid, "owner": tc.owner}}})
			reply(requests["resize"], M{})
			reply(requests["modes"], M{"screen": tc.screen})
			reply(requests["data.connect"], M{"ticket": "test"})
			if tc.take {
				next := read()
				if str(next, "method") != "session.own_block" || str(obj(next, "payload"), "mode") != "take" {
					t.Fatalf("expected full-screen takeover, got %v", next)
				}
				reply(next, M{})
			}
			select {
			case err := <-done:
				if err != nil {
					t.Fatal(err)
				}
			case <-time.After(time.Second):
				t.Fatal("unexpected extra control request")
			}
		})
	}
}

func TestMeasuredMountBeforeReplies(t *testing.T) {
	const sid, bid = "session:test", "block:test"
	for _, failure := range []string{"data.connect", "resize", "session.own_block"} {
		t.Run(failure, func(t *testing.T) {
			control, peer := testSocketPair(t, controlProtocol)
			d := &publicDesktop{publicClient: publicConnection(control, ""), clientID: "me",
				orderedWrites: true, orderedResizes: true, sizes: map[string]terminalSizeRequest{}}
			d.attached[sid] = true
			block := M{"block_id": bid, "creator_name": terminal}
			d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{block}}}}}}
			cancelled := false
			dial := &terminalDial{cancel: func() { cancelled = true }}
			d.upgrade, d.prepared, d.preparedAt = dial, bid, time.Now()
			d.background = backgroundPanes{"old": {session: "session:old", paused: true}}
			_, m, err := d.watch(M{"blocks": []any{bid}, "interactive": bid, "prefetch_session_id": sid,
				"sizes": M{bid: M{"cols": 87.0, "rows": 31.0, "cell_width_px": 9.0, "cell_height_px": 18.0}}})
			if err != nil || m.restoringSession(bid) != sid || m.restoringSession("old") != "" ||
				m.restoring[0].dial != dial || cancelled || d.upgrade != nil || d.streams[bid] != nil {
				t.Fatalf("expected an unpublished mount with a prepared connection, got %v, %v", m, err)
			}
			var replies []M
			for _, method := range []string{"session.disown_block", "data.connect", "resize", "modes", "session.own_block"} {
				var req M
				if err := peer.ReadJSON(&req); err != nil {
					t.Fatal(err)
				}
				p := obj(req, "payload")
				if method == "resize" {
					if str(req, "method") != "client.action" || str(p, "action") != terminal+".resize" ||
						str(p, "session_id") != sid || str(p, "block_id") != bid || p["method"] != nil ||
						num(obj(p, "args"), "columns", 0) != 87 {
						t.Fatalf("initial grid must precede client.key in the ordered queue: %v", req)
					}
				} else if first(str(p, "method"), str(req, "method")) != method {
					t.Fatalf("expected %s, got %v", method, req)
				}
				reply := M{"type": "response", "id": req["id"], "payload": M{"screen": "alternate"}}
				if method == failure {
					reply["error"] = M{"code": "not_found", "message": "pane closed"}
				}
				replies = append(replies, reply)
			}
			slices.Reverse(replies)
			for _, reply := range replies {
				if err := peer.WriteJSON(reply); err != nil {
					t.Fatal(err)
				}
			}
			if err := m.run(d.publicClient); err != nil {
				t.Fatal(err)
			}
			o := m.restoring[0]
			failed := map[string]*controlQuery{"data.connect": o.ticket, "resize": o.grid, "session.own_block": o.claim}[failure]
			if !cancelled || o.stream != nil || o.err == nil || o.err != failed.err {
				t.Fatalf("did not abandon rejected mount: %+v", o)
			}
		})
	}
}

func TestMeasuredMountEligibility(t *testing.T) {
	const sid, bid = "session:test", "block:test"
	block := M{"block_id": bid, "creator_name": terminal}
	view := M{"windows": []any{M{"layers": []any{M{"blocks": []any{block}}}}}}
	size := terminalSizeRequest{cols: 87, rows: 31, width: 9, height: 18}
	d := &publicDesktop{publicClient: &publicClient{attached: map[string]bool{sid: true}, views: map[string]M{sid: view}},
		orderedWrites: true, orderedResizes: true, sizes: map[string]terminalSizeRequest{bid: size}}
	group := []*terminalOpen{{sid: sid, bid: bid, mode: "interactive", resize: M{}}}
	if !d.canTypeDuringOpen(group, sid, maxControlBatch-4) ||
		d.canTypeDuringOpen(group, sid, maxControlBatch-3) || d.canTypeDuringOpen(group, "other", 0) {
		t.Fatal("wrong batch limit or session")
	}
	for name, change := range map[string]func(*publicDesktop){
		"legacy writes":  func(d *publicDesktop) { d.orderedWrites = false },
		"legacy resizes": func(d *publicDesktop) { d.orderedResizes = false },
		"detached":       func(d *publicDesktop) { d.attached = nil },
		"pane moved":     func(d *publicDesktop) { d.views = nil },
		"restored":       func(d *publicDesktop) { d.restored = map[string]string{bid: sid} },
		"exited":         func(d *publicDesktop) { d.details = map[string]M{bid: {"exited": true}} },
		"no pixels": func(d *publicDesktop) {
			d.sizes = map[string]terminalSizeRequest{bid: {cols: 87, rows: 31}}
		},
	} {
		c := publicClient{attached: d.attached, views: d.views}
		test := &publicDesktop{publicClient: &c, orderedWrites: true, orderedResizes: true, sizes: d.sizes}
		change(test)
		if test.canTypeDuringOpen(group, sid, 0) {
			t.Errorf("unexpected early input for %s", name)
		}
	}
	block["creator_name"] = "plugin"
	if d.canTypeDuringOpen(group, sid, 0) {
		t.Fatal("plugin cannot use terminal input")
	}
}

// A first visit overlaps the sidebar requests. A stale, unsolicited or
// mismatched reply must not hide a live session or override the saved tab.
func TestDesktopLargeFirstVisit(t *testing.T) {
	conn, server := testSocketPair(t, "rex.control.v1")
	d := &publicDesktop{publicClient: publicConnection(conn, "")}
	var ids []string
	var directory, entries []M
	for i := range maxControlBatch + 4 {
		sid := id("session")
		session := M{"session_id": sid}
		ids = append(ids, sid)
		directory = append(directory, session)
		entries = append(entries, M{"session": session, "view": M{"session_id": sid, "revision": i + 1}})
	}
	done := make(chan error, 1)
	go func() {
		_, err := d.subscribe(M{"preferred_session_id": ids[0]})
		done <- err
	}()
	read := func(method string) M {
		t.Helper()
		var q M
		if err := server.ReadJSON(&q); err != nil || q["method"] != method {
			t.Fatalf("expected %s, got %v: %v", method, q["method"], err)
		}
		return q
	}
	reply := func(q, result M) {
		t.Helper()
		if err := server.WriteJSON(M{"type": "response", "id": q["id"], "payload": result}); err != nil {
			t.Fatal(err)
		}
	}
	start := read("session.bootstrap")
	reply(read("client.keymap"), M{})
	reply(start, M{"client_id": "client", "attach_all": M{"sessions": directory}, "selected_session": entries[0]})
	a, b := read("session.bootstrap"), read("session.bootstrap")
	for i, request := range []M{a, b} {
		p := obj(request, "payload")
		members := list(p, "attach_session_ids")
		first := 1 + i*maxControlBatch
		if p["event_scope"] != "session" || p["data_tickets"] != nil || p["preferred_session_id"] != nil ||
			len(members) != min(maxControlBatch, len(ids)-first) {
			t.Fatal("bad request scope", p)
		}
		for j, member := range members {
			if member != ids[first+j] {
				t.Fatal("wrong attachment", member)
			}
		}
	}
	reply(b, M{"client_id": "another client", "attached_sessions": entries[maxControlBatch+1:]})
	// Omit one target and supply an unsolicited view from the next group.
	reply(a, M{"client_id": "client", "attached_sessions": entries[2 : maxControlBatch+2]})
	for _, i := range []int{1, maxControlBatch + 1, maxControlBatch + 2, maxControlBatch + 3} {
		q := read("session.attach")
		if obj(q, "payload")["session_id"] != ids[i] {
			t.Fatal("unexpected fallback", q)
		}
		reply(q, M{"client_id": "client", "view": entries[i]["view"]})
	}
	select {
	case err := <-done:
		if err != nil || d.active != ids[0] || !slices.Equal(ids, d.sessions) || len(d.attached) != len(ids) {
			t.Fatal("failed first launch", err, d.active, len(d.attached))
		}
	case <-time.After(2 * time.Second):
		t.Fatal("additional control round trip")
	}
}

func TestDesktopStartupRoundTrips(t *testing.T) {
	for _, flavor := range []string{"current", "legacy"} {
		t.Run(flavor, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, "")}
			sid := id("session")
			session := M{"session_id": sid, "label": "project"}
			directory := M{"sessions": []M{session}}
			view := M{"session_id": sid, "windows": []M{}}
			done := make(chan error, 1)
			go func() {
				_, err := d.subscribe(M{})
				done <- err
			}()
			respond := func(method string, payload, failure M) {
				t.Helper()
				var req M
				if err := server.ReadJSON(&req); err != nil {
					t.Fatal(err)
				}
				if req["method"] != method {
					t.Fatalf("expected %s, got %v", method, req["method"])
				}
				if (method == "session.bootstrap" || method == "session.attach_all") &&
					str(obj(req, "payload"), "event_scope") != "session" {
					t.Fatalf("%s should subscribe to session changes", method)
				}
				reply := M{"type": "response", "id": req["id"], "payload": payload}
				if failure != nil {
					reply["error"] = failure
				}
				if err := server.WriteJSON(reply); err != nil {
					t.Fatal(err)
				}
			}
			if flavor == "current" {
				respond("session.bootstrap", M{"attach_all": directory, "client_id": "test", "selected_session": M{"session": session, "view": view}}, nil)
			} else {
				respond("session.bootstrap", nil, M{"code": "not_supported", "message": "unknown method"})
			}
			respond("client.keymap", M{}, nil)
			if flavor == "legacy" {
				respond("session.attach_all", directory, nil)
				respond("session.attach", M{"view": view, "client_id": "test"}, nil)
			}
			select {
			case err := <-done:
				if err != nil || d.active != sid || !d.attached[sid] || d.clientID != "test" || str(d.views[sid], "session_id") != sid {
					t.Fatalf("bad startup result %v, active %q, client %q", err, d.active, d.clientID)
				}
			case <-time.After(3 * time.Second):
				t.Fatal("extra round trip while opening a known session")
			}
		})
	}
}

// A reconnect with many saved sessions must obtain tickets for just the
// preferred session. Hold the replies until the entire batch is on the wire.
func TestDesktopReconnectSidebar(t *testing.T) {
	for _, mode := range []string{"current", "stale", "failed", "mismatched"} {
		t.Run(mode, func(t *testing.T) {
			conn, server := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, "unix://"+t.TempDir()+"/unused.sock")}
			var ids []any
			var sessions, entries []M
			for range maxTerminalOpens + 2 {
				sid := id("session")
				ids = append(ids, sid)
				s := M{"session_id": sid}
				sessions = append(sessions, s)
				entries = append(entries, M{"session": s, "view": M{"session_id": sid, "windows": []M{}}})
			}
			last := len(ids) - 1
			preferred := ids[last]
			if mode == "stale" {
				preferred = id("session")
				ids[last] = preferred
			}
			done := make(chan error, 1)
			go func() {
				_, err := d.subscribe(M{"prepare_selected": true, "preferred_session_id": preferred,
					"attach_session_ids": ids})
				done <- err
			}()
			read := func(method string) M {
				t.Helper()
				var q M
				if err := server.ReadJSON(&q); err != nil || str(q, "method") != method {
					t.Fatalf("expected %s, got %v, %v", method, q, err)
				}
				return q
			}
			reply := func(q, payload M) {
				t.Helper()
				r := M{"type": "response", "id": q["id"], "payload": payload}
				if payload == nil {
					r["error"] = M{"code": "not_supported"}
				}
				if err := server.WriteJSON(r); err != nil {
					t.Fatal(err)
				}
			}
			main := read("session.bootstrap")
			side := read("session.bootstrap")
			keys := read("client.keymap")
			p, other := obj(main, "payload"), obj(side, "payload")
			if p["preferred_session_id"] != preferred || p["attach_session_ids"] != nil ||
				len(list(p, "data_tickets")) != 1 || other["data_tickets"] != nil ||
				!slices.Equal(ids[:last], list(other, "attach_session_ids")) {
				t.Fatal("unexpected startup scope", p, other)
			}
			reply(keys, M{})
			background := M{"client_id": "test", "attached_sessions": entries[:last]}
			switch mode {
			case "failed":
				background = nil
			case "mismatched":
				background["client_id"] = "wrong"
			}
			reply(side, background)
			reply(main, M{"client_id": "test", "attach_all": M{"sessions": sessions}, "selected_session": entries[last]})
			if mode == "failed" || mode == "mismatched" {
				for i := range last {
					q := read("session.attach")
					if obj(q, "payload")["session_id"] != ids[i] {
						t.Fatal("unexpected fallback target", q)
					}
					reply(q, M{"client_id": "test", "view": entries[i]["view"]})
				}
			}
			select {
			case err := <-done:
				if err != nil || len(d.attached) != len(ids) || d.active != sessions[last]["session_id"] {
					t.Fatalf("bad selection %q, %d attachments, %v", d.active, len(d.attached), err)
				}
			case <-time.After(2 * time.Second):
				t.Fatal("unexpected extra request during reconnect")
			}
		})
	}
}

// Withhold every response until a complete group of panes has been
// requested. Return each group in reverse order, including the final pane
// that crosses the group boundary.
func TestDesktopInspectionRoundTrips(t *testing.T) {
	conn, server := testSocketPair(t, "rex.control.v1")
	d := &publicDesktop{publicClient: publicConnection(conn, ""), details: map[string]M{}}
	sid := id("session")
	var panes []any
	for range 33 {
		panes = append(panes, M{"block_id": id("block"), "creator_name": terminal})
	}
	layer := M{"layer_id": id("layer"), "blocks": panes}
	window := M{"window_id": id("window"), "layers": []any{layer}}
	d.sessions = []string{sid}
	d.attached[sid] = true
	d.views[sid] = M{"session_id": sid, "windows": []any{window}}
	done := make(chan error, 1)
	go func() {
		_, err := d.snapshot(false, nil)
		done <- err
	}()
	for _, count := range []int{32, 1} {
		var responses []M
		for range 3 * count {
			var req M
			if err := server.ReadJSON(&req); err != nil {
				t.Fatal(err)
			}
			p := obj(req, "payload")
			bid := str(p, "block_id")
			var value M
			switch str(p, "method") {
			case "process":
				value = M{"child": M{"name": "cat", "cwd": "/" + bid}}
			case "title":
				value = M{"title": bid}
			case "program_status":
				value = M{"records": []any{M{"state": "working", "msg": "work " + bid}}}
			default:
				t.Fatal("unexpected inspection", req)
			}
			responses = append(responses, M{"id": req["id"], "type": "response", "payload": value})
		}
		for i := len(responses) - 1; i >= 0; i-- {
			if err := server.WriteJSON(responses[i]); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	for _, item := range panes {
		bid := str(item.(M), "block_id")
		got := d.details[bid]
		if got["title"] != bid || got["cwd"] != "/"+bid || got["message"] != "work "+bid {
			t.Fatalf("mismatched inspection for %q: %v", bid, got)
		}
	}
}
