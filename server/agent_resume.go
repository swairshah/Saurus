package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

// Only SessionStart reads hook JSON. A prompt, cwd or command never
// becomes a server request, even when the agent sends unrelated fields.
func hookConversation(input io.Reader) string {
	if input == nil {
		return ""
	}
	var event struct {
		Name string `json:"hook_event_name"`
		ID   string `json:"session_id"`
	}
	if json.NewDecoder(io.LimitReader(input, 64<<10)).Decode(&event) != nil ||
		event.Name != "SessionStart" || !identifiers["uuid"].MatchString(event.ID) {
		return ""
	}
	return event.ID
}

func hookID(kind, value string) bool {
	id, ok := strings.CutPrefix(value, kind+":")
	return ok && identifiers["uuid"].MatchString(id)
}

// Resolve the caller on this machine only. Never use the home server,
// start a daemon, or include labels or terminal contents in model context.
func hookTarget(block, conversation string) M {
	if !hookID("block", block) {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	dialer := websocket.Dialer{NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", socketPath())
	}}
	conn, err := upgradeControl(ctx, "http://localhost", dialer)
	if err != nil {
		return nil
	}
	defer conn.Close()
	if _, err = welcomeClient(ctx, conn); err != nil {
		return nil
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	client := publicConnection(conn, "")
	if conversation != "" {
		_, _ = client.call("saurus.agent_resume", M{"block_id": block, "conversation_id": conversation})
	}
	target, err := client.target(block, "block", "", "")
	if err != nil || str(target, "block_id") != block {
		return nil
	}
	return target
}

// Follow only the hook's own shell wrappers from the kernel's socket peer.
// A non-foreground result is never trusted without a separate launcher check.
func agentHookProcess(helper, foreground int) int {
	if helper <= 1 || foreground <= 1 || helper == foreground {
		return 0
	}
	pid, _ := processDetails(helper)
	for depth := 0; pid > 1 && depth < 8; depth++ {
		if pid == foreground {
			return pid
		}
		parent, info := processDetails(pid)
		if info["user_id"] != os.Geteuid() {
			return 0
		}
		if !resumeShell(str(info, "path")) {
			return pid
		}
		pid = parent
	}
	return 0
}

// Only the foreground executable and an allowlisted UUID select the command.
// Never run a command, cwd, environment or launch flags from the hook JSON.
func (live *liveCommand) agentCommand(id string) []string {
	if !identifiers["uuid"].MatchString(id) || len(live.argv) == 0 {
		return nil
	}
	path := str(live.owner, "path")
	script := scriptProgram(path, live.argv, live.cwd)
	for _, name := range []string{"claude", "codex"} {
		program := resolveProgram(name, live.env["PATH"])
		args := live.argv[1:]
		if !sameProgram(program, path) {
			if !sameProgram(program, script) {
				continue
			}
			args = args[1:]
		}
		if name == "claude" {
			if slices.Contains(args, "-p") || slices.Contains(args, "--print") {
				return nil
			}
			return []string{name, "--resume", id}
		}
		if slices.Contains(args, "exec") || slices.Contains(args, "e") || slices.Contains(args, "review") {
			return nil
		}
		return []string{name, "resume", id}
	}
	return nil
}

func (d *Server) agentResume(peer *Peer, p M) (M, error) {
	if peer == nil || peer.local == nil || peer.remote != nil || peer.origin != "" {
		return nil, &requestError{"forbidden", "agent hooks require the local server socket", 403}
	}
	helper, _ := peer.local["pid"].(int)
	d.Lock()
	defer d.Unlock()
	b := d.blocks[str(p, "block_id")]
	if b == nil || b.Creator != terminal || b.held || b.closed || b.Exited || b.token == "" ||
		d.opts.noRestore || d.stopping || d.config == nil || d.configError != "" {
		return M{}, nil
	}
	pid := b.foreground()
	if b.resume != nil && b.resume.PID == pid && !b.resume.hook {
		return M{}, nil
	}
	agent := agentHookProcess(helper, pid)
	if agent == 0 {
		return M{}, nil
	}
	child := 0
	if agent != pid {
		child = agent
	}
	live := b.inspectForeground(pid, &d.config.resume, child)
	if live == nil {
		return M{}, nil
	}
	argv := live.agentCommand(str(p, "conversation_id"))
	if argv == nil {
		return M{}, nil
	}
	b.resume = &Resume{PID: pid, Time: time.Now().Unix(), Argv: argv, Cwd: live.cwd, hook: true, reviewChild: child}
	d.checkProgram(b, false)
	return M{}, nil
}
