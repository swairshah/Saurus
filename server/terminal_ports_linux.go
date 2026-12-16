package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/hex"
	"net"
	"os"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// Follow only jobs descended from the terminal's child. A daemon which
// starts a new session or drops the controlling PTY is no longer a target.
func linuxJobTTY(dir string) string {
	data, err := os.ReadFile(dir + "/stat")
	if err != nil {
		return ""
	}
	// The parenthesized command name can contain spaces and ')' characters.
	stat := string(data)
	end := strings.LastIndexByte(stat, ')')
	if end < 0 {
		return ""
	}
	fields := strings.Fields(stat[end+1:])
	if len(fields) < 5 || fields[4] == "0" {
		return ""
	}
	return fields[4]
}

// The kernel lists each address as native-endian 32-bit words, even for IPv6.
func linuxListenerAddress(raw string) (string, int, error) {
	encoded, number, _ := strings.Cut(raw, ":")
	b, err := hex.DecodeString(encoded)
	if err != nil || len(b) != net.IPv4len && len(b) != net.IPv6len {
		return "", 0, unix.EINVAL
	}
	for i := 0; i < len(b); i += 4 {
		binary.BigEndian.PutUint32(b[i:], binary.NativeEndian.Uint32(b[i:]))
	}
	port, err := strconv.ParseUint(number, 16, 16)
	return net.IP(b).String(), int(port), err
}

func terminalListeners(ctx context.Context, pid int) ([]terminalListener, string) {
	root := "/proc/" + strconv.Itoa(pid)
	tty := linuxJobTTY(root)
	if tty == "" {
		return nil, "unsupported"
	}
	owners := map[string][]int{}
	status := "ok"
	jobs := []int{pid}
	seen := map[int]bool{pid: true}
	for len(jobs) > 0 {
		if ctx.Err() != nil {
			return nil, "partial"
		}
		id := jobs[0]
		jobs = jobs[1:]
		dir := "/proc/" + strconv.Itoa(id)
		var st unix.Stat_t
		if unix.Stat(dir, &st) != nil || int(st.Uid) != os.Geteuid() || linuxJobTTY(dir) != tty {
			continue
		}
		threads, err := os.ReadDir(dir + "/task")
		if err != nil {
			status = "partial"
		}
		for _, thread := range threads {
			if ctx.Err() != nil {
				return nil, "partial"
			}
			children, err := os.ReadFile(dir + "/task/" + thread.Name() + "/children")
			if err != nil {
				status = "partial"
				continue
			}
			for _, value := range strings.Fields(string(children)) {
				child, err := strconv.Atoi(value)
				if err != nil || child <= 0 || seen[child] {
					continue
				}
				if len(seen) == maxPortProcesses {
					status = "partial"
					break
				}
				seen[child] = true
				jobs = append(jobs, child)
			}
		}
		fds, err := os.ReadDir(dir + "/fd")
		if err != nil {
			status = "partial"
			continue
		}
		for _, fd := range fds {
			if ctx.Err() != nil {
				return nil, "partial"
			}
			path, err := os.Readlink(dir + "/fd/" + fd.Name())
			if err != nil {
				continue
			}
			if inode, ok := strings.CutPrefix(path, "socket:["); ok {
				key := strings.TrimSuffix(inode, "]")
				owners[key] = append(owners[key], id)
			}
		}
	}
	if len(owners) == 0 {
		return nil, status
	}
	var listeners []terminalListener
	// Only resolve sockets already identified on this PTY. Reading the
	// per-namespace tables works on minimal systems without lsof or ss.
	for _, network := range []string{"tcp", "tcp6"} {
		table, err := os.Open(root + "/net/" + network)
		if err != nil {
			if network != "tcp6" || !os.IsNotExist(err) {
				status = "partial"
			}
			continue
		}
		rows := bufio.NewScanner(table)
		for rows.Scan() {
			if ctx.Err() != nil {
				status = "partial"
				break
			}
			fields := strings.Fields(rows.Text())
			if len(fields) < 10 || fields[3] != "0A" {
				continue
			}
			for _, owner := range owners[fields[9]] {
				address, port, err := linuxListenerAddress(fields[1])
				if err == nil {
					listeners = append(listeners, terminalListener{owner, port, address})
				}
			}
		}
		if rows.Err() != nil {
			status = "partial"
		}
		table.Close()
	}
	return listeners, status
}

// The kernel tables are per network namespace. Look up only sockets owned
// by processes in the requested job tree, even when several PTYs share a host.
func readTerminalListeners(ctx context.Context, pids []int) map[int]listenerResult {
	results := make(map[int]listenerResult, len(pids))
	for _, pid := range pids {
		if ctx.Err() != nil {
			break
		}
		listeners, status := terminalListeners(ctx, pid)
		results[pid] = listenerResult{listeners, status}
	}
	return results
}
