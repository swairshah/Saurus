package main

import (
	"fmt"
	"testing"
	"time"
)

// Keep the first 32 panes' inspections outstanding, accept an unrelated
// foreground request, then reply in reverse order and release pane 33.
func TestStartupMetadataDoesNotHoldTheDisplay(t *testing.T) {
	control, peer := testSocketPair(t, controlProtocol)
	const sid = "session:lab"
	d := &publicDesktop{
		publicClient: publicConnection(control, ""), details: map[string]M{},
		previews: map[string]*prefetchedPane{"pane-0": {sid: sid}},
	}
	var batch controlBatch
	inspections := map[string]paneInspection{}
	for i := range maxInspectionBatch/3 + 1 {
		bid := fmt.Sprintf("pane-%d", i)
		inspections[bid] = batch.inspect(sid, M{"block_id": bid, "creator_name": terminal})
	}
	if !d.startMetadata(batch, inspections) || len(d.details) != len(inspections) {
		t.Fatal("initial layout waited for process reports")
	}
	read := func() M {
		t.Helper()
		var req M
		if err := peer.ReadJSON(&req); err != nil {
			t.Fatal(err)
		}
		return req
	}
	reply := func(req, payload M) {
		t.Helper()
		if err := peer.WriteJSON(M{"id": req["id"], "type": "response", "payload": payload}); err != nil {
			t.Fatal(err)
		}
	}
	respond := func(req M) {
		p := obj(req, "payload")
		id := str(p, "block_id")
		switch str(p, "method") {
		case "title":
			reply(req, M{"title": id})
		case "program_status":
			reply(req, M{"records": []M{{"state": "done"}}})
		case "process":
			reply(req, M{"child": M{"name": "zsh", "cwd": "/lab/" + id}})
		default:
			t.Fatalf("unexpected inspection %v", req)
		}
	}
	held := make([]M, maxInspectionBatch)
	for i := range held {
		held[i] = read()
	}
	done := make(chan error, 1)
	go func() {
		_, err := d.call("block.method", M{"session_id": sid, "block_id": "pane-0", "method": "resize"})
		done <- err
	}()
	resize := read()
	if str(obj(resize, "payload"), "method") != "resize" {
		t.Fatalf("exceeded batch limit or delayed resize: %v", resize)
	}
	respond(held[len(held)-1])
	reply(resize, M{})
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("resize waited for sidebar")
	}
	for i := len(held) - 2; i >= 0; i-- {
		respond(held[i])
	}
	for range 3 {
		respond(read())
	}
	select {
	case err := <-d.startup.ready:
		if err := d.finishMetadata(err); err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("missing initial metadata")
	}
	for bid, info := range d.details {
		if info["title"] != bid || info["program"] != "zsh" || info["cwd"] != "/lab/"+bid ||
			info["state"] != "done" || info["metadata_pending"] != nil {
			t.Fatalf("wrong metadata for %s: %v", bid, info)
		}
	}
	if d.startup != nil || d.completedPane != "" || len(d.changed) == 0 {
		t.Fatal("initial report did not refresh quietly")
	}
}

func TestStartupNeedsSelectedDisplayAndOnlyTerminals(t *testing.T) {
	var batch controlBatch
	d := &publicDesktop{}
	pane := batch.inspect("s", M{"block_id": "b", "creator_name": terminal})
	if d.startMetadata(batch, map[string]paneInspection{"b": pane}) {
		t.Fatal("background host requested early layout")
	}
	d.previews = map[string]*prefetchedPane{"b": {}}
	plugin := batch.inspect("s", M{"block_id": "p", "creator_name": "custom"})
	if d.startMetadata(batch, map[string]paneInspection{"b": pane, "p": plugin}) {
		t.Fatal("published plugin without its methods")
	}
}
