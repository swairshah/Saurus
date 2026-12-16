package main

import (
	"fmt"
	"os"
	"os/exec"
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

// A Saurus pane's SSH_AUTH_SOCK follows the pane when it moves. Resolve
// those links once so a later move never switches the agent being shared.
// Reject a route back to this session before replacing a working forward.
func agentDialPath(path, sid string) (string, error) {
	dial := path
	for range 32 {
		dir := agentDirectory{dir: filepath.Dir(path)}
		managed := strings.HasPrefix(filepath.Base(dir.dir), "saurus-agent-")
		if managed && (path == dir.path("s", sid) || path == dir.path("f", sid)) {
			return "", fmt.Errorf("cannot forward a session's SSH agent back to itself, use --agent with a separate socket")
		}
		next, err := os.Readlink(path)
		if err != nil {
			if managed && os.IsNotExist(err) {
				return "", fmt.Errorf("no active SSH agent in the source session")
			}
			return dial, nil
		}
		if !filepath.IsAbs(next) {
			next = filepath.Join(dir.dir, next)
		}
		path = filepath.Clean(next)
		if managed {
			dial = path
		}
	}
	return "", fmt.Errorf("too many symbolic links in SSH agent path")
}

// Use a dedicated SSH channel. ForwardAgent selects the relay independently
// of the login identity. The local path is never part of the remote command.
func sshAgentForward(host, sid, path string) error {
	target, opts, err := sshConnection(host, false)
	if err != nil {
		return err
	}
	// Starting a daemon under this connection would give it the temporary
	// agent as its default for every session. Only use an existing daemon.
	args := []string{"forward", "ssh-agent", "--autostart=false", "--watch-stdin"}
	if sid != "" {
		args = append(args, "--session", sid)
	}
	opts = append(opts, "-T", "-o", "ControlMaster=no", "-o", "ControlPath=none",
		"-o", "ForwardAgent=$SAURUS_FORWARD_SOCKET", "--", target.user+target.host, remoteCommand(args))
	cmd := exec.Command("ssh", opts...)
	cmd.Env = append(os.Environ(), "SAURUS_FORWARD_SOCKET="+path)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	// Hold an empty pipe open for the remote helper's lifetime, even when
	// the local application's stdin is redirected from /dev/null.
	input, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	defer input.Close()
	if err := cmd.Run(); err != nil {
		if exit, ok := err.(*exec.ExitError); ok && exit.ExitCode() > 0 {
			return exitStatus(exit.ExitCode())
		}
		return err
	}
	return nil
}

// The server has one agent listener per session. Keep the disconnected
// block on restart, replace a live one, and leave unrelated forwards alone.
// The dial path always comes from this invocation, never from the server.
func (g *forwardGroup) agentBlock(c *websocket.Conn, sid, owner, path string) (string, error) {
	view, err := g.rpc(c, "session.list_blocks", M{"session_id": sid})
	if err != nil {
		return "", err
	}
	for _, b := range asMaps(view, "blocks") {
		if str(b, "flavor") != tunnel+".listen" || str(b, "creator_name") != tunnel {
			continue
		}
		key := str(b, "block_id")
		args := M{"session_id": sid, "block_id": key}
		info, err := g.rpc(c, tunnel+".info", args)
		if err != nil {
			return "", err
		}
		if !flag(info, "ssh_agent", false) {
			continue
		}
		// Agent forwards are unique per session. The reference keeps the
		// initial client_target in the metadata even if the socket changes.
		if str(b, "owner") == "" {
			reply, err := g.rpc(c, "session.own_block", M{"session_id": sid, "block_ids": []string{key}, "mode": "request"})
			if err != nil {
				return "", err
			}
			if str(findRow(reply, "blocks", "block_id", key), "owner") != owner {
				return "", fmt.Errorf("another client took over the agent forward")
			}
			return key, nil
		}
		if _, err := g.rpc(c, "block.close", args); err != nil {
			return "", err
		}
	}
	created, err := g.rpc(c, "session.new_block", M{"session_id": sid, "label": "fwd -R ssh-agent:" + path,
		"flavor": tunnel + ".listen", "options": M{"ssh_agent": true, "client_target": path}})
	if err != nil {
		return "", err
	}
	if str(created, "block_id") == "" {
		return "", fmt.Errorf("missing agent forward block ID")
	}
	return str(created, "block_id"), nil
}
