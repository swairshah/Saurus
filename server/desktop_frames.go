package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

// Only a Saurus desktop subscription can opt into these WebSocket messages.
// The first byte is outside the JSON alphabet. The next 16 bytes are the
// block UUID, followed by the unmodified PTY bytes. All messages use the
// same queue so layout changes, replays and output stay in order.
const (
	desktopOutput   byte = 1
	desktopReplay   byte = 2
	desktopDeferred byte = 3
	desktopHeader        = 1 + len(uuid.UUID{})
)

// Negotiate in the bridge, which may be installed on the SSH host separately
// from the Mac app. Keep the application's newline-delimited JSON unchanged.
func withTerminalFrames(msg []byte) []byte {
	if !bytes.Contains(msg, []byte(`"saurus.subscribe"`)) {
		return msg
	}
	var req map[string]json.RawMessage
	if json.Unmarshal(msg, &req) != nil || string(req["method"]) != `"saurus.subscribe"` {
		return msg
	}
	args := make(map[string]json.RawMessage)
	if raw := req["payload"]; raw != nil && (json.Unmarshal(raw, &args) != nil || args == nil) {
		return msg
	}
	if args["terminal_frames"] != nil {
		return msg
	}
	args["terminal_frames"] = json.RawMessage("1")
	req["payload"] = encoded(args)
	return encoded(req)
}

func desktopFrameType(buf []byte) int {
	if len(buf) >= desktopHeader && buf[0] >= desktopOutput && buf[0] <= desktopDeferred {
		return websocket.BinaryMessage
	}
	return websocket.TextMessage
}

func terminalPacket(binary bool, kind byte, bid string, data []byte) []byte {
	if binary && data != nil {
		if raw, ok := strings.CutPrefix(bid, "block:"); ok && len(raw) == 36 {
			if id, err := uuid.Parse(raw); err == nil && id.String() == raw {
				buf := make([]byte, desktopHeader+len(data))
				buf[0] = kind
				copy(buf[1:], id[:])
				copy(buf[desktopHeader:], data)
				return buf
			}
		}
	}
	m := M{"type": "output", "block_id": bid, "data": data}
	if kind == desktopReplay {
		m["type"] = "replay"
	} else if kind == desktopDeferred {
		m["deferred"] = true
	}
	return encoded(m)
}

func terminalJSON(buf []byte) ([]byte, error) {
	if desktopFrameType(buf) != websocket.BinaryMessage {
		return nil, errors.New("invalid desktop terminal frame")
	}
	bid := "block:" + uuid.UUID(buf[1:desktopHeader]).String()
	return terminalPacket(false, buf[0], bid, buf[desktopHeader:]), nil
}
