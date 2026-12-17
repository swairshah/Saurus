package main

import (
	"slices"
	"testing"
	"time"
)

// A directory update can coincide with a label change, a pane change and
// the closure of an unrelated session. Never wait for untouched layouts.
func TestPublicDirectoryRefresh(t *testing.T) {
	conn, peer := testSocketPair(t, "rex.control.v1")
	d := &publicDesktop{publicClient: publicConnection(conn, ""), sessions: []string{"a", "b", "c", "d"}}
	for _, sid := range d.sessions {
		d.attached[sid] = true
		d.views[sid] = M{"session_id": sid, "label": sid, "revision": 1.0}
	}
	d.active = "c"
	d.event(wireEvent("session_label_changed", M{"session_id": "a", "label": "renamed"}))
	d.event(wireEvent("session_view_changed", M{"session_id": "b", "revision": 2}))
	d.event(wireEvent("session_moved", M{"session_id": "d", "before_session_id": "a"}))
	d.event(wireEvent("session_destroyed", M{"session_id": "c"}))
	d.event(wireEvent("session_created", M{"session_id": "e", "label": "new"}))
	directory := M{"sessions": []any{
		M{"session_id": "d", "label": "d"}, M{"session_id": "a", "label": "renamed"},
		M{"session_id": "b", "label": "b"}, M{"session_id": "e", "label": "new"},
	}}
	layout := func(sid, label string, revision int) M {
		return M{"session_id": sid, "label": label, "revision": revision}
	}
	// Withhold replies until the whole batch arrives and return them in
	// reverse order. An unrelated view request would stall this refresh.
	refresh := func(inFlight func(), batches ...map[string]M) {
		t.Helper()
		done := make(chan error, 1)
		go func() {
			_, err := d.snapshot(false, nil)
			done <- err
		}()
		for i, want := range batches {
			var replies []M
			for len(want) > 0 {
				var req M
				if err := peer.ReadJSON(&req); err != nil {
					t.Fatalf("waiting for %v: %v", want, err)
				}
				key := str(req, "method") + ":" + str(obj(req, "payload"), "session_id")
				payload, ok := want[key]
				if !ok {
					t.Fatalf("unexpected directory query %s, still waiting for %v", key, want)
				}
				delete(want, key)
				replies = append(replies, M{"type": "response", "id": req["id"], "payload": payload})
			}
			if i == 0 && inFlight != nil {
				inFlight()
			}
			slices.Reverse(replies)
			for _, reply := range replies {
				if err := peer.WriteJSON(reply); err != nil {
					t.Fatal(err)
				}
			}
		}
		select {
		case err := <-done:
			if err != nil {
				t.Fatal(err)
			}
		case <-time.After(time.Second):
			t.Fatal("refresh requested more views after receiving all changed sessions")
		}
	}
	refresh(func() {
		d.event(wireEvent("session_view_changed", M{"session_id": "d", "revision": 3}))
	}, map[string]M{
		"session.list:":    directory,
		"session.view:a":   layout("a", "renamed", 2),
		"session.view:b":   layout("b", "b", 2),
		"session.attach:e": {"client_id": "client:1", "view": layout("e", "new", 1)},
	})
	if !slices.Equal(d.sessions, []string{"d", "a", "b", "e"}) || d.active != "d" ||
		d.attached["c"] || d.views["c"] != nil || !d.attached["e"] || d.views["a"]["label"] != "renamed" ||
		num(d.views["b"], "revision", 0) != 2 || num(d.views["d"], "revision", 0) != 1 {
		t.Fatal("bad incremental reconciliation", d.sessions, d.views)
	}
	refresh(nil, map[string]M{"session.view:d": layout("d", "d", 3)})
	if num(d.views["d"], "revision", 0) != 3 {
		t.Fatal("lost concurrent layout change")
	}
	d.event(wireEvent("session_moved", M{"session_id": "d"}))
	refresh(nil, map[string]M{"session.list:": directory})

	// A rename can overtake the session event announcing it.
	asMaps(directory, "sessions")[1]["label"] = "late"
	d.event(wireEvent("session_moved", M{"session_id": "a"}))
	refresh(nil, map[string]M{"session.list:": directory},
		map[string]M{"session.view:a": layout("a", "late", 4)})
	if str(d.views["a"], "label") != "late" || num(d.views["a"], "revision", 0) != 4 {
		t.Fatal("published an outdated label or revision")
	}

	// Undo can restore the original ID between snapshots. A session.view
	// call would return the layout without restoring event delivery.
	d.event(wireEvent("session_destroyed", M{"session_id": "b"}))
	d.event(wireEvent("session_created", M{"session_id": "b", "label": "b"}))
	d.event(wireEvent("session_created", M{"session_id": "gone"}))
	d.event(wireEvent("session_destroyed", M{"session_id": "gone"}))
	refresh(nil, map[string]M{
		"session.list:":    directory,
		"session.attach:b": {"client_id": "client:1", "view": layout("b", "b", 5)},
	})
	if !d.attached["b"] || num(d.views["b"], "revision", 0) != 5 {
		t.Fatal("reused a stale attachment after Undo")
	}
	// A delete can race the two requests, including when attach replies first.
	d.event(wireEvent("session_created", M{"session_id": "lost"}))
	refresh(nil, map[string]M{
		"session.list:":       directory,
		"session.attach:lost": {"client_id": "client:1", "view": layout("lost", "lost", 1)},
	})
	if d.attached["lost"] || d.views["lost"] != nil {
		t.Fatal("new attachment outlived its directory entry")
	}

	// A recovery request, unlike a directory event, has no reliable
	// change set. Revalidate the retained sessions as well.
	d.refreshSoon()
	all := map[string]M{"session.list:": directory}
	for sid, view := range d.views {
		all["session.view:"+sid] = view
	}
	refresh(nil, all)
}

func TestPublicPrimaryHostDirectory(t *testing.T) {
	for _, tc := range []struct {
		name, endpoint string
		request, track bool
	}{
		{"local Rex", "unix:///tmp/primary.sock", true, true},
		{"secondary socket", "unix:///tmp/secondary.sock", false, false},
		{"network", "https://studio.example.com", true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			conn, peer := testSocketPair(t, "rex.control.v1")
			d := &publicDesktop{publicClient: publicConnection(conn, tc.endpoint)}
			changed := wireEvent("hosts_changed", M{"hash": "changed"})
			key := id("host")
			entries := M{"hosts": []M{
				{"label": "missing ID", "endpoints": []string{"ssh://missing"}},
				{"id": id("host"), "label": "broken", "endpoints": []string{}},
				{"id": key, "label": "Studio", "endpoints": []string{"ssh://office", "/tmp/studio.sock"}, "icon": "macmini"},
			}}
			done := make(chan error, 1)
			run := func(startup bool, payload, failure M) {
				t.Helper()
				go func() {
					var err error
					if startup {
						_, err = d.subscribe(M{"local_hosts": tc.request})
					} else {
						_, err = d.snapshot(false, nil)
					}
					done <- err
				}()
				// Require the initial directory alongside the other startup
				// calls, even before a single reply has arrived.
				var methods []string
				if startup {
					methods = []string{"session.bootstrap", "client.keymap"}
				}
				if tc.track && (startup || payload != nil || failure != nil) {
					methods = append(methods, "hosts.list")
				}
				var replies []M
				for _, method := range methods {
					var req M
					if err := peer.ReadJSON(&req); err != nil || req["method"] != method {
						t.Fatalf("expected %s, got %v (%v)", method, req, err)
					}
					reply := M{"type": "response", "id": req["id"], "payload": M{}}
					switch method {
					case "session.bootstrap":
						reply["payload"] = M{"client_id": "me", "attach_all": M{"sessions": []M{}}}
					case "hosts.list":
						reply["payload"], reply["error"] = payload, failure
						if failure != nil {
							// A second update during the list request must survive it.
							d.event(changed)
						}
					}
					replies = append(replies, reply)
				}
				for _, reply := range replies {
					if err := peer.WriteJSON(reply); err != nil {
						t.Fatal(err)
					}
				}
				select {
				case err := <-done:
					if err != nil {
						t.Fatal(err)
					}
				case <-time.After(2 * time.Second):
					t.Fatal("unexpected extra round trip")
				}
			}
			run(true, entries, nil)
			if !tc.track {
				d.event(changed)
				if len(d.hosts) != 0 || len(d.changed) != 0 || d.refreshHosts {
					t.Fatal("followed a secondary directory")
				}
				return
			}
			if len(d.hosts) != 1 || d.hosts[0]["host_id"] != key || d.hosts[0]["address"] != "ssh://office" ||
				obj(d.hosts[0], "record")["icon"] != "macmini" ||
				!slices.Equal(d.hosts[0]["endpoints"].([]string), []string{"ssh://office", "/tmp/studio.sock"}) {
				t.Fatal(d.hosts)
			}
			run(false, nil, nil)
			d.event(changed)
			d.event(changed)
			run(false, nil, M{"code": "not_supported"})
			if len(d.hosts) != 1 {
				t.Fatal("lost saved hosts on a failed refresh or an unrelated snapshot")
			}
			run(false, M{"hosts": []M{}}, nil)
			if d.hosts == nil || len(d.hosts) != 0 {
				t.Fatal("did not apply the final empty list")
			}
		})
	}
}
