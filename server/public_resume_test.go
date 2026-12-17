package main

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// Cut the download at a known frame boundary so the test is independent
// of socket buffer sizes. Read the first frame in several smaller pieces.
func TestByteReceiver(t *testing.T) {
	for _, mode := range []string{"resume", "wrong nonce", "second loss", "late failure", "refused"} {
		t.Run(mode, func(t *testing.T) {
			dir, err := os.MkdirTemp("/tmp", "sa-download-")
			if err != nil {
				t.Fatal(err)
			}
			defer os.RemoveAll(dir)
			path := filepath.Join(dir, "server.sock")
			t.Setenv("SAURUS_SOCKET", path)
			listener, err := net.Listen("unix", path)
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			var calls atomic.Int32
			welcome, _ := dataWelcome(23)
			ticket := []byte("test-ticket-1234")
			prefix := bytes.Repeat([]byte("abc"), 20000)
			tail := []byte("suffix")
			server := http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				up := websocket.Upgrader{Subprotocols: []string{byteProtocol}}
				c, err := up.Upgrade(w, req, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer c.Close()
				c.SetReadDeadline(time.Now().Add(3 * time.Second))
				n := calls.Add(1)
				kind, hello, err := c.ReadMessage()
				if err != nil || kind != websocket.BinaryMessage {
					t.Errorf("bad greeting %d: %v", n, err)
					return
				}
				if n == 1 {
					if !bytes.Equal(hello, append([]byte{1}, ticket...)) {
						t.Error("incorrect initial ticket")
						return
					}
					c.WriteMessage(websocket.BinaryMessage, welcome)
					c.WriteMessage(websocket.BinaryMessage, prefix)
					return
				}
				if n != 2 || len(hello) != 25 || hello[0] != 2 || !bytes.Equal(hello[1:17], welcome[1:17]) ||
					binary.LittleEndian.Uint64(hello[17:]) != uint64(len(prefix)) {
					t.Error("incorrect retry count, key or offset")
					return
				}
				replacement, _ := dataWelcome(23)
				switch mode {
				case "wrong nonce":
					replacement[24]++
				case "refused":
					replacement = []byte{0x82, 3}
				}
				c.WriteMessage(websocket.BinaryMessage, replacement)
				if mode == "second loss" {
					return
				}
				c.WriteMessage(websocket.BinaryMessage, tail)
				c.WriteMessage(websocket.BinaryMessage, nil)
				code := websocket.CloseNormalClosure
				if mode == "late failure" {
					code = websocket.CloseInternalServerErr
				}
				c.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(code, ""), time.Now().Add(time.Second))
			})}
			go server.Serve(listener)
			defer server.Close()

			s, err := openStream("", base64.RawURLEncoding.EncodeToString(ticket))
			if err != nil {
				t.Fatal(err)
			}
			defer s.close()
			var buf bytes.Buffer
			err = copyPreview(&buf, s, int64(len(prefix)+len(tail)))
			if err == nil {
				err = s.ack()
			}
			want := prefix
			if mode == "resume" || mode == "late failure" {
				want = append(want, tail...)
			}
			if (err == nil) != (mode == "resume") || !bytes.Equal(buf.Bytes(), want) || calls.Load() != 2 {
				t.Fatalf("received %d bytes over %d connections, error %v", buf.Len(), calls.Load(), err)
			}
		})
	}
}

func TestByteReceiverCanceledDownload(t *testing.T) {
	client, conn := testSocketPair(t, byteProtocol)
	d := &Server{}
	output, _ := d.startBytes(conn, "tester", nil)
	defer output.stop()
	output.inputDone = true
	watched := make(chan struct{})
	go func() {
		output.watch(conn)
		close(watched)
	}()
	// A preview window or local file writer can disappear between frames.
	s := &byteSocket{conn: client, receiver: &byteReceiver{current: client}}
	s.close()
	select {
	case <-watched:
		if d.pausedRelays != 0 || len(d.liveBytes) != 0 {
			t.Fatal("deliberately canceled download occupied a resume slot")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("download remained active after cancellation")
	}
}
