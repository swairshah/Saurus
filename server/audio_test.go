package main

import (
	"bytes"
	"encoding/base64"
	"io"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestAudioFileFormats(t *testing.T) {
	samples := bytes.Repeat([]byte{1, 2, 3, 4}, 320)
	for _, p := range []pcmFormat{microphonePCM, speakerPCM} {
		data := append(p.header(uint32(len(samples))), samples...)
		r, err := p.readWave(bytes.NewReader(data))
		if err != nil {
			t.Fatal(err)
		}
		got, err := io.ReadAll(r)
		if err != nil || !bytes.Equal(samples, got) {
			t.Fatal("PCM mismatch")
		}
		for _, offset := range []int{0, 8, 12, 16, 20, 22, 24, 32, 34, 36, 40} {
			bad := bytes.Clone(data)
			bad[offset] ^= 1
			if _, err := p.readWave(bytes.NewReader(bad)); err == nil {
				t.Fatal("accepted invalid WAVE field", offset)
			}
		}
	}
}

func TestAudioOwnershipAndStreaming(t *testing.T) {
	f := setup(t)
	f.create()
	sid := str(asMaps(f.call("session.list", M{}), "sessions")[0], "session_id")
	f.call("session.attach", M{"session_id": sid})
	srv := httptest.NewServer(f.d.mux())
	defer srv.Close()
	open := audioDialer(t, srv)
	for _, flavor := range []string{"speaker", "microphone"} {
		proto := speakerProtocol
		if flavor == "microphone" {
			proto = micProtocol
		}
		bid := str(f.call("session.new_block", M{"session_id": sid, "flavor": audio + "." + flavor}), "block_id")
		req := func(ref, protocol string) M {
			return M{"session_id": sid, "block_id": bid, "data_ref_id": ref, "subprotocol": protocol}
		}
		external := &Peer{ID: "foreign", remote: &transportPeer{principal: "ts:test"}}
		if _, e := f.d.call(external, "data.connect", req("device", deviceProtocol)); e == nil {
			t.Fatal("remote peer became a local device")
		}
		device := open(f.call("data.connect", req("device", deviceProtocol)), deviceProtocol, true)
		if _, e := f.d.call(external, "data.connect", req("audio", proto)); e == nil {
			t.Fatal("nonowner acquired stream")
		}
		invalid := f.call("data.connect", req("audio", proto))
		f.call("session.disown_block", M{"session_id": sid, "block_ids": []string{bid}})
		f.call("session.own_block", M{"session_id": sid, "block_ids": []string{bid}})
		open(invalid, proto, false)
		key := f.call("data.connect", req("audio", proto))
		client := open(key, proto, true)
		open(key, proto, false)
		src, dst := client, device
		if flavor == "speaker" {
			src, dst = device, client
			if _, ready, e := src.ReadMessage(); e != nil || !bytes.Equal(ready, []byte{1}) {
				t.Fatal(e, ready)
			}
		}
		data := bytes.Repeat([]byte{0, 1, 2, 3}, 160)
		if err := sendAudio(src, data); err != nil {
			t.Fatal(err)
		}
		if _, received, e := dst.ReadMessage(); e != nil || !bytes.Equal(data, received) {
			t.Fatal(e, "stream mismatch")
		}
		f.call("block.close", M{"session_id": sid, "block_id": bid})
		if _, _, e := dst.ReadMessage(); e == nil {
			t.Fatal("audio survived block closure")
		}
	}
}

func audioDialer(t *testing.T, srv *httptest.Server) func(M, string, bool) *websocket.Conn {
	t.Helper()
	return func(key M, proto string, accept bool) *websocket.Conn {
		raw, e := base64.RawURLEncoding.DecodeString(str(key, "ticket"))
		if e != nil {
			t.Fatal(e)
		}
		dial := websocket.Dialer{Subprotocols: []string{proto}}
		conn, _, e := dial.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"/api/data", nil)
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { conn.Close() })
		conn.SetReadDeadline(time.Now().Add(3 * time.Second))
		if e = sendAudio(conn, append([]byte{1}, raw...)); e != nil {
			t.Fatal(e)
		}
		_, hello, e := conn.ReadMessage()
		if e != nil || len(hello) == 0 || accept != (hello[0] == 0x81) {
			t.Fatal(e, hello)
		}
		return conn
	}
}

type audioProbe struct {
	mic     bool
	data    []byte
	stopped chan struct{}
	calls   int
}

func (p *audioProbe) status(mic bool) M {
	return M{"backend": "probe", "ready": true, "listening": mic}
}
func (p *audioProbe) open(mic bool) audioEndpoint { p.mic = mic; return p }
func (p *audioProbe) transfer(buf []byte) int {
	p.calls++
	if p.calls%3 == 0 {
		return 0
	}
	n := min(len(buf), 480)
	if p.mic {
		p.data = append(p.data, buf[:n]...)
	} else {
		n = copy(buf[:n], p.data)
		p.data = p.data[n:]
	}
	return n
}
func (p *audioProbe) pending() int { return 0 }
func (p *audioProbe) close()       { close(p.stopped) }

func TestNativeAudioStreaming(t *testing.T) {
	for _, flavor := range []string{"microphone", "speaker"} {
		t.Run(flavor, func(t *testing.T) {
			mic := flavor == "microphone"
			probe := &audioProbe{stopped: make(chan struct{})}
			proto := micProtocol
			samples := bytes.Repeat([]byte{127, 128, 255, 15}, 960)
			if !mic {
				proto = speakerProtocol
				probe.data = bytes.Clone(samples)
			}
			f := setup(t)
			f.d.deviceBackend = probe
			srv := httptest.NewServer(f.d.mux())
			defer srv.Close()
			open := audioDialer(t, srv)
			create := func() M {
				info := f.call("session.create", M{"layout": leaf("/bin/cat")})
				sid := str(info, "session_id")
				f.call("session.attach", M{"session_id": sid})
				bid := str(f.call("session.new_block", M{"session_id": sid, "flavor": audio + "." + flavor}), "block_id")
				return M{"session_id": sid, "block_id": bid, "data_ref_id": "audio", "subprotocol": proto}
			}
			primary, secondary := create(), create()
			key := f.call("data.connect", primary)
			stale := f.call("data.connect", secondary)
			ws := open(key, proto, true)
			open(stale, proto, false)
			if _, err := f.d.call(f.p, "data.connect", secondary); err == nil {
				t.Fatal("another session could take the active device")
			}
			if mic {
				if err := sendAudio(ws, samples); err != nil {
					t.Fatal(err)
				}
				if err := sendAudio(ws, nil); err != nil {
					t.Fatal(err)
				}
				if _, reply, err := ws.ReadMessage(); err != nil || len(reply) != 0 {
					t.Fatal("drain", reply, err)
				}
			} else {
				if _, frame, err := ws.ReadMessage(); err != nil || !bytes.Equal(samples, frame) {
					t.Fatal("speaker data", len(frame), err)
				}
				f.call("session.disown_block", M{"session_id": primary["session_id"], "block_ids": []string{str(primary, "block_id")}})
				if _, _, err := ws.ReadMessage(); err == nil {
					t.Fatal("recording survived owner change")
				}
			}
			select {
			case <-probe.stopped:
			case <-time.After(3 * time.Second):
				t.Fatal("device remained open")
			}
			if mic && !bytes.Equal(probe.data, samples) {
				t.Fatal("microphone data truncated")
			}
		})
	}
}
