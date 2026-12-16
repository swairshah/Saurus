package main

import (
	"os"
	"strings"

	"github.com/gorilla/websocket"
)

// A forwarding helper publishes the short hostname used by Rex. The label
// helps select a previous helper. The server still decides who may own it.
func (g *forwardGroup) labelForwardClient(c *websocket.Conn) (string, error) {
	name, err := os.Hostname()
	if err != nil {
		return "", err
	}
	label, _, _ := strings.Cut(name, ".")
	_, err = g.rpc(c, "client.set_label", M{"label": label})
	return label, err
}

type forwardMapping struct {
	reverse        bool
	listen, target string
}

// A server-side socket must be matched as typed. In particular ~/ may
// resolve to different directories on the client and the server.
func forwardMatch(reverse bool, listen, target, path string) forwardMapping {
	if path != "" {
		if reverse {
			listen = path
		} else {
			target = path
		}
	}
	canonical := func(addr string) string {
		if port, ok := strings.CutPrefix(addr, "localhost:"); ok {
			return "127.0.0.1:" + port
		}
		return addr
	}
	return forwardMapping{reverse, canonical(listen), canonical(target)}
}

func previousMapping(info, client M, label string) (forwardMapping, bool) {
	if str(info, "last_owner") == "" || flag(info, "ssh_agent", false) {
		return forwardMapping{}, false
	}
	// When the server expires a disconnected client its blocks become
	// orphaned. Until then leave other machines' pending forwards alone.
	if client != nil && (str(client, "connection_state") != "lost" || label == "" || str(obj(client, "info"), "label") != label) {
		return forwardMapping{}, false
	}
	path := str(info, "requested_path")
	switch str(info, "flavor") {
	case "listen":
		return forwardMatch(true, str(info, "address"), str(info, "client_target"), path), true
	case "dial":
		return forwardMatch(false, str(info, "client_address"), str(info, "target"), path), true
	}
	return forwardMapping{}, false
}

func idleForwards(c *websocket.Conn, sid, label string) (map[forwardMapping]string, error) {
	view, err := rpc(c, "session.list_blocks", M{"session_id": sid})
	if err != nil {
		return nil, err
	}
	available := make(map[forwardMapping]string)
	var clients M
	for _, b := range asMaps(view, "blocks") {
		if str(b, "creator_name") != tunnel || str(b, "owner") != "" {
			continue
		}
		if clients == nil {
			clients, err = rpc(c, "client.list", M{})
			if err != nil {
				return nil, err
			}
		}
		key := str(b, "block_id")
		info, err := rpc(c, tunnel+".info", M{"session_id": sid, "block_id": key})
		if err != nil {
			return nil, err
		}
		client := findRow(clients, "clients", "client_id", str(info, "last_owner"))
		if m, ok := previousMapping(info, client, label); ok {
			available[m] = key
		}
	}
	return available, nil
}
