package main

import (
	"context"
	"errors"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// Restrict lsof to this user's jobs on the selected controlling terminal.
// This includes a development server started by a shell or package runner.
func terminalListeners(ctx context.Context, pid int) ([]terminalListener, string) {
	root, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil || root == nil || root.Eproc.Tdev == -1 {
		return nil, "unsupported"
	}
	procs, err := unix.SysctlKinfoProcSlice("kern.proc.tty", int(root.Eproc.Tdev))
	if err != nil {
		return nil, "unsupported"
	}
	status := "ok"
	var names []string
	for _, process := range procs {
		if process.Eproc.Tdev != root.Eproc.Tdev || int(process.Eproc.Ucred.Uid) != os.Geteuid() {
			continue
		}
		if len(names) >= maxPortProcesses {
			status = "partial"
			break
		}
		names = append(names, strconv.Itoa(int(process.Proc.P_pid)))
	}
	if len(names) == 0 {
		return nil, "unsupported"
	}
	out, err := exec.CommandContext(ctx, "/usr/sbin/lsof", "-nP", "-a", "-p", strings.Join(names, ","), "-iTCP", "-sTCP:LISTEN", "-Fptn").Output()
	if err != nil {
		// lsof returns 1 when the selection matches no open files.
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != 1 || ctx.Err() != nil {
			return nil, "unsupported"
		}
		if len(exit.Stderr) != 0 {
			status = "partial"
		}
	}
	var ports []terminalListener
	var owner int
	var family string
	for _, line := range strings.Split(string(out), "\n") {
		if len(line) < 2 {
			continue
		}
		switch line[0] {
		case 'p':
			owner, _ = strconv.Atoi(line[1:])
			family = ""
		case 't':
			family = line[1:]
		case 'n':
			address, raw, err := net.SplitHostPort(line[1:])
			if err != nil || owner <= 0 {
				continue
			}
			if address == "*" {
				address = "0.0.0.0"
				if family == "IPv6" {
					address = "::"
				}
			}
			port, err := forwardPort(raw)
			if err == nil {
				ports = append(ports, terminalListener{owner, port, address})
			}
		}
	}
	return ports, status
}
