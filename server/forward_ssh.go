package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Carry both the control connection and the per-stream connections over
// one private OpenSSH socket forward. The listener can then use port zero
// on either side and is visible to forward ls and close just like HTTPS.
func sshForwardSocket(host string, autostart bool, target *forwardTarget) (context.Context, string, func(), error) {
	dest, opts, err := sshConnection(host, false)
	if err != nil {
		return nil, "", nil, err
	}
	address := dest.user + dest.host
	if target != nil {
		target.serverName = dest.host
	}
	args := []string{"whoami", "--json"}
	if !autostart {
		args = append(args, "--autostart=false")
	}
	query := exec.Command("ssh", append(opts, "-T", "--", address, remoteCommand(args))...)
	query.Stderr = os.Stderr
	raw, err := query.Output()
	if err != nil {
		return nil, "", nil, fmt.Errorf("locate remote Saurus server: %w", err)
	}
	var server struct {
		Endpoint string `json:"endpoint"`
	}
	if json.Unmarshal(raw, &server) != nil {
		return nil, "", nil, fmt.Errorf("missing remote server identity")
	}
	u, err := url.Parse(server.Endpoint)
	if err != nil || u.Scheme != "unix" || u.Host != "" || !filepath.IsAbs(u.Path) || strings.ContainsAny(u.Path, ":\x00\r\n") {
		return nil, "", nil, fmt.Errorf("expected an absolute remote Unix socket")
	}
	dir, err := os.MkdirTemp("/tmp", "saurus-fwd-")
	if err != nil {
		return nil, "", nil, err
	}
	socket := filepath.Join(dir, "control")
	// Hold the session open with an empty pipe. If this process is
	// killed, EOF still tells SSH to close its local listener.
	cmd := exec.Command("ssh", append(opts, "-T", "-o", "ExitOnForwardFailure=yes", "-o", "ControlPath=none", "-L", socket+":"+u.Path, "--", address, "cat")...)
	cmd.Stderr = os.Stderr
	// Let the foreground client close its blocks before tearing down SSH.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	pipe, err := cmd.StdinPipe()
	if err != nil {
		os.RemoveAll(dir)
		return nil, "", nil, err
	}
	if err = cmd.Start(); err != nil {
		pipe.Close()
		os.RemoveAll(dir)
		return nil, "", nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	go func() { cmd.Wait(); cancel() }()
	closeSocket := func() {
		pipe.Close()
		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
			cmd.Process.Kill()
			<-ctx.Done()
		}
		os.RemoveAll(dir)
	}
	timer := time.NewTimer(15 * time.Second)
	defer timer.Stop()
	tick := time.NewTicker(15 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			closeSocket()
			return nil, "", nil, fmt.Errorf("SSH closed before forwarding the server socket")
		case <-timer.C:
			closeSocket()
			return nil, "", nil, fmt.Errorf("timed out waiting for the SSH socket")
		case <-tick.C:
			if fi, e := os.Lstat(socket); e == nil && fi.Mode()&os.ModeSocket != 0 {
				return ctx, "unix://" + socket, closeSocket, nil
			}
		}
	}
}
