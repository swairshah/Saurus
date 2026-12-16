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

// One lsof per batch, restricted to the user's processes on the requested
// controlling terminals. Attribute each result only to its original PTY.
func readTerminalListeners(ctx context.Context, pids []int) map[int]listenerResult {
	results := make(map[int]listenerResult, len(pids))
	roots := map[int]int{}
	var names []string
	for _, pid := range pids {
		root, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
		if err != nil || root == nil || root.Eproc.Tdev == -1 {
			continue
		}
		procs, err := unix.SysctlKinfoProcSlice("kern.proc.tty", int(root.Eproc.Tdev))
		if err != nil {
			continue
		}
		status := "ok"
		before := len(names)
		for _, process := range procs {
			if process.Eproc.Tdev != root.Eproc.Tdev || int(process.Eproc.Ucred.Uid) != os.Geteuid() {
				continue
			}
			if len(names)-before >= maxPortProcesses {
				status = "partial"
				break
			}
			child := int(process.Proc.P_pid)
			roots[child] = pid
			names = append(names, strconv.Itoa(child))
		}
		if len(names) > before {
			results[pid] = listenerResult{status: status}
		}
	}
	if len(names) == 0 {
		return nil
	}
	out, err := exec.CommandContext(ctx, "/usr/sbin/lsof", "-nP", "-a", "-p", strings.Join(names, ","), "-iTCP", "-sTCP:LISTEN", "-Fptn").Output()
	if err != nil {
		// lsof returns 1 when the selection matches no open files.
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != 1 || ctx.Err() != nil {
			return nil
		}
		if len(exit.Stderr) != 0 {
			for pid := range results {
				results[pid] = listenerResult{status: "partial"}
			}
		}
	}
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
			pid, ok := roots[owner]
			if !ok {
				continue
			}
			address, raw, err := net.SplitHostPort(line[1:])
			if err != nil {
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
				entry := results[pid]
				entry.listeners = append(entry.listeners, terminalListener{owner, port, address})
				results[pid] = entry
			}
		}
	}
	return results
}
