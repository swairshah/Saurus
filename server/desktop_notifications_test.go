package main

import (
	"encoding/json"
	"reflect"
	"testing"
)

func TestDesktopNotificationSubscription(t *testing.T) {
	desktop := &Peer{gui: true, notices: true, out: make(chan []byte, 4)}
	legacy := &Peer{gui: true, out: make(chan []byte, 4)}
	listener := &Peer{scope: "all", out: make(chan []byte, 4)}
	d := &Server{peers: map[string]*Peer{"desktop": desktop, "legacy": legacy, "listener": listener}}
	data := M{"session_id": "work", "block_id": "build", "title": "Check", "body": "Done; ok"}
	d.event("terminal.progress_report", data)
	d.event("terminal.desktop_notification", data)
	if len(desktop.out) != 1 || len(legacy.out) != 0 || len(listener.out) != 2 {
		t.Fatal("unexpected delivery, snapshot or missing public events")
	}
	var packet M
	if err := json.Unmarshal(<-desktop.out, &packet); err != nil || str(packet, "type") != "event" ||
		!reflect.DeepEqual(packet["payload"], wireEvent("terminal.desktop_notification", data)) {
		t.Fatal(packet, err)
	}
	desktop.attach("work")
	delete(d.peers, "listener")
	d.event("terminal.desktop_notification", data)
	if len(desktop.out) != 1 {
		t.Fatal("duplicate delivery for attached client")
	}
	for range 10 {
		d.event("terminal.desktop_notification", data)
	}
	if len(desktop.out) != 2 {
		t.Fatal("notification burst consumed reserved control capacity")
	}
}

func TestPublicDesktopNotificationSubscription(t *testing.T) {
	r := &publicClient{changed: make(chan struct{}, 1), metadata: map[string]bool{}, revisions: map[string]bool{}}
	data := M{"session_id": "work", "block_id": "build", "title": "Check", "body": "Done; ok"}
	frame := wireEvent("terminal.desktop_notification", data)
	r.event(frame)
	r.notices = make(chan M, 1)
	r.event(wireEvent("plugin.desktop_notification", data))
	r.event(wireEvent("terminal.progress_report", data))
	r.event(wireEvent("terminal.selection_copied", data))
	if len(r.notices) != 0 {
		t.Fatal("non-notification reached the desktop")
	}
	r.event(frame)
	r.event(frame)
	if len(r.notices) != 1 || !reflect.DeepEqual(<-r.notices, M{"type": "event", "payload": frame}) {
		t.Fatal("lost or malformed notification")
	}
	if len(r.changed) != 0 || len(r.metadata) != 0 || len(r.revisions) != 0 || r.refreshList {
		t.Fatal("notification triggered a refresh")
	}
}
