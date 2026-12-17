package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"path/filepath"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// The same sequence can finish before layout, during handoff, or long
// afterwards. The rest of the final message belongs to live output.
func TestSelectedSnapshotBoundary(t *testing.T) {
	for _, tc := range []struct {
		name string
		size int
	}{
		{"before layout", 1450000},
		{"record spans read ahead limit", maxReplayFrame + 700},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c, peer := testSocketPair(t, dataProtocol)
			c.SetReadDeadline(time.Now().Add(5 * time.Second))
			s := &terminalStream{c: c, filter: metadataFilter{prefix: []byte("\x1b_rex1;42;")}}
			defer s.close()
			header := []byte("GHOSTSNP\x01\x00")
			record := make([]byte, 10+tc.size)
			binary.LittleEndian.PutUint16(record, 1)
			binary.LittleEndian.PutUint32(record[2:], uint32(tc.size))
			end := make([]byte, 10)
			binary.LittleEndian.PutUint16(end, 6)
			want := bytes.Join([][]byte{header, record, end}, nil)
			s.startSnapshot()
			write := func(data []byte) {
				t.Helper()
				if err := peer.WriteMessage(websocket.BinaryMessage, data); err != nil {
					t.Fatal(err)
				}
			}
			write(want[:5])
			for offset := 5; offset < len(want)-3; offset += 32 << 10 {
				write(want[offset:min(offset+(32<<10), len(want)-3)])
			}
			tail := []byte("immediate\x1b_rex1;42;marker\x1b\\tail")
			write(append(bytes.Clone(want[len(want)-3:]), tail...))

			var replay int
			var got string
			offset, err := s.initialOutput(maxSnapshot, func(frame []byte) error {
				replay++
				if !bytes.Equal(frame, want) {
					t.Fatalf("frame has %d bytes, expected %d", len(frame), len(want))
				}
				return nil
			}, func(part []byte, metadata bool) error {
				if metadata {
					got += "[" + string(part) + "]"
				} else {
					got += string(part)
				}
				return nil
			})
			if err != nil || offset != uint64(len(want)+len(tail)) || replay != 1 || got != "immediate[marker]tail" || s.first != nil {
				t.Fatalf("offset=%d replay=%d tail=%q error=%v", offset, replay, got, err)
			}
		})
	}
}

func TestSelectedDisplaySuperseded(t *testing.T) {
	t.Setenv("SAURUS_SOCKET", filepath.Join(t.TempDir(), "unused.sock"))
	control, peer := testSocketPair(t, controlProtocol)
	const sid, bid = "session:old", "block:old"
	block := M{"block_id": bid, "creator_name": terminal}
	layer := M{"blocks": []any{block}}
	d := &publicDesktop{publicClient: publicConnection(control, ""), orderedWrites: true, orderedResizes: true}
	d.attached[sid] = true
	d.views[sid] = M{"windows": []any{M{"layers": []any{layer}}}}
	defer d.cancelUpgrade()

	// A split, network connection, and already retained pane use their own paths.
	other := M{"block_id": "block:other", "creator_name": terminal}
	layer["blocks"] = []any{block, other}
	d.prepareDisplay(sid, bid)
	if d.selected != nil {
		t.Fatal("started a partial split")
	}
	layer["blocks"] = []any{block}
	d.endpoint = "https://example.invalid"
	d.prepareDisplay(sid, bid)
	if d.selected != nil {
		t.Fatal("bypassed the network upgrade path")
	}
	d.endpoint = ""
	d.background = backgroundPanes{bid: {session: sid, paused: true}}
	d.prepareDisplay(sid, bid)
	if d.selected != nil {
		t.Fatal("competed with parked display restoration")
	}
	delete(d.background, bid)
	if _, err := d.prepareTab(M{"block_id": bid}, false); err != nil || d.selected == nil {
		t.Fatal("missing selected display", err)
	}
	p := d.selected
	var req M
	if err := peer.ReadJSON(&req); err != nil || str(req, "method") != "data.connect" || str(obj(req, "payload"), "block_id") != bid {
		t.Fatalf("expected a single data ticket, got %v (%v)", req, err)
	}
	// The user selects an already open pane before the ticket reply.
	d.streams = map[string]*terminalStream{"block:other": {}}
	layer["blocks"] = []any{other}
	if _, err := d.prepareTab(M{"block_id": "block:other"}, false); err != nil || d.selected != nil {
		t.Fatal("selection kept stale display", err)
	}
	select {
	case _, ok := <-p.ready:
		if ok {
			t.Fatal("stale display promoted")
		}
	case <-time.After(time.Second):
		t.Fatal("old display waited for its ticket")
	}
	if _, held := d.restoreReplies.Load(req["id"]); held {
		t.Fatal("abandoned ticket still registered")
	}
}

// When layout beats the display ticket, a second viewer must complete the
// full-screen takeover before the snapshot starts. The resize and both
// ownership requests use the control socket while the ticket waits.
func TestSelectedDisplayWaitsForSharedGrid(t *testing.T) {
	control, peer := testSocketPair(t, controlProtocol)
	c, _ := testSocketPair(t, dataProtocol)
	const sid, bid = "session:shared", "block:table"
	block := M{"block_id": bid, "creator_name": terminal}
	p := &selectedDisplay{sid: sid, bid: bid, ready: make(chan *terminalStream), measured: make(chan struct{}), claimed: make(chan struct{})}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	p.cancel = cancel
	d := &publicDesktop{publicClient: publicConnection(control, ""), selected: p, orderedWrites: true, orderedResizes: true,
		sizes: map[string]terminalSizeRequest{}, clientID: "narrow"}
	d.attached[sid] = true
	d.views[sid] = M{"windows": []any{M{"layers": []any{M{"blocks": []any{block}}}}}}
	_, m, err := d.watch(M{"blocks": []any{bid}, "visible_blocks": []any{bid}, "interactive": bid, "prefetch_session_id": sid,
		"sizes": M{bid: M{"cols": 106.0, "rows": 34.0, "cell_width_px": 9.0, "cell_height_px": 18.0}}})
	if err != nil || m == nil || m.opening != p.ready || d.selected != nil {
		t.Fatal("lost display before grid", err)
	}
	select {
	case <-p.measured:
	default:
		t.Fatal("unmeasured selection")
	}

	// Deliver the ticket while the initial claim is in flight.
	go func() {
		defer close(p.ready)
		if p.beforeGreeting(ctx) {
			select {
			case p.ready <- &terminalStream{c: c}:
			case <-ctx.Done():
			}
		}
	}()
	done := make(chan error, 1)
	go func() { done <- m.run(d.publicClient) }()
	for _, want := range []string{"client.action", "block.method", "session.own_block", "session.own_block"} {
		var msg M
		if err := peer.ReadJSON(&msg); err != nil || str(msg, "method") != want {
			t.Fatal("unexpected control request", msg, err)
		}
		select {
		case <-p.claimed:
			t.Fatal("allowed snapshot before final ownership reply")
		default:
		}
		payload := M{"screen": "alternate", "blocks": []any{M{"block_id": bid, "owner": "wide"}}}
		if err := peer.WriteJSON(M{"id": msg["id"], "type": "response", "payload": payload}); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case err := <-done:
		if err != nil || m.restoring[0].stream == nil || !m.restoring[0].stream.measuring {
			t.Fatal("missing display after claim", err)
		}
	case <-time.After(4 * time.Second):
		t.Fatal("greeting blocked on completed grid")
	}
}
