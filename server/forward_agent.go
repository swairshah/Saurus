package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/gorilla/websocket"
)

const forwardAgentHelp = `Forward a local SSH agent to the terminals in a session.

  saurus forward ssh-agent [-s SESSION] [--agent PATH]

The default socket is SSH_AUTH_SOCK. Use --agent to select another socket.
Only forward to trusted machines. Other users who can act as the server
account can ask the forwarded agent to sign requests while connected.

This command stays in the foreground. Interrupt it to restore the server's
agent. A second forward replaces the first. Use saurus forward ls to see
the block or saurus forward close ID to stop it after a disconnect.

Existing shells use the new agent unless their profile sets SSH_AUTH_SOCK
itself. Moving a window switches its terminals to the destination session.`

func selectedAgentSocket(options map[string]string) (string, error) {
	path, supplied := options["--agent"]
	if !supplied {
		path = os.Getenv("SSH_AUTH_SOCK")
	}
	if path == "" {
		return "", fmt.Errorf("no SSH agent to forward, set SSH_AUTH_SOCK or supply --agent PATH")
	}
	if strings.ContainsAny(path, "\r\n\x00") {
		return "", fmt.Errorf("invalid agent socket path")
	}
	return filepath.Abs(expand(path))
}

// The server has one agent listener per session. Keep the disconnected
// block on restart, replace a live one, and leave unrelated forwards alone.
// The dial path always comes from this invocation, never from the server.
func agentBlock(c *websocket.Conn, sid, owner, path string) (string, error) {
	view, err := rpc(c, "session.list_blocks", M{"session_id": sid})
	if err != nil {
		return "", err
	}
	for _, b := range asMaps(view, "blocks") {
		if str(b, "flavor") != tunnel+".listen" || str(b, "creator_name") != tunnel {
			continue
		}
		key := str(b, "block_id")
		args := M{"session_id": sid, "block_id": key}
		info, err := rpc(c, tunnel+".info", args)
		if err != nil {
			return "", err
		}
		if !flag(info, "ssh_agent", false) {
			continue
		}
		if str(b, "owner") == "" && str(info, "client_target") == path {
			reply, err := rpc(c, "session.own_block", M{"session_id": sid, "block_ids": []string{key}, "mode": "request"})
			if err != nil {
				return "", err
			}
			if str(findRow(reply, "blocks", "block_id", key), "owner") != owner {
				return "", fmt.Errorf("another client took over the agent forward")
			}
			return key, nil
		}
		if _, err := rpc(c, "block.close", args); err != nil {
			return "", err
		}
	}
	created, err := rpc(c, "session.new_block", M{"session_id": sid, "label": "fwd -R ssh-agent:" + path,
		"flavor": tunnel + ".listen", "options": M{"ssh_agent": true, "client_target": path}})
	if err != nil {
		return "", err
	}
	if str(created, "block_id") == "" {
		return "", fmt.Errorf("missing agent forward block ID")
	}
	return str(created, "block_id"), nil
}
