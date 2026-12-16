package main

import (
	"context"
	"fmt"
	"slices"
	"time"
)

type terminalListener struct {
	pid, port int
	address   string
}

const maxPortProcesses = 256

// Called with the server lock. Never hold up input, PTY output or other
// sessions during an OS query. Discard results if the pane changed jobs.
func (d *Server) listeningPorts(b *Block) M {
	response := M{"status": "unsupported", "ports": []M{}, "processes": []M{}}
	if b.Exited || b.PID <= 0 || b.pty == nil {
		return response
	}
	pid, pty := b.PID, b.pty
	var listeners []terminalListener
	var status string
	func() {
		d.Unlock()
		defer d.Lock()
		ctx, cancel := context.WithTimeout(context.Background(), 1200*time.Millisecond)
		defer cancel()
		listeners, status = terminalListeners(ctx, pid)
	}()
	if d.blocks[b.ID] != b || b.Exited || b.PID != pid || b.pty != pty {
		return response
	}
	slices.SortFunc(listeners, func(a, b terminalListener) int {
		if a.port != b.port {
			return a.port - b.port
		}
		if a.pid != b.pid {
			return a.pid - b.pid
		}
		if a.address < b.address {
			return -1
		}
		if a.address > b.address {
			return 1
		}
		return 0
	})
	listeners = slices.Compact(listeners)
	if len(listeners) > maxPortProcesses {
		listeners = listeners[:maxPortProcesses]
		response["truncated"] = true
		status = "partial"
	}
	now := time.Now().UTC().Truncate(time.Second)
	seen := map[string]time.Time{}
	described := map[int]bool{}
	ports, processes := []M{}, []M{}
	for _, p := range listeners {
		key := fmt.Sprintf("%d/%s/%d", p.pid, p.address, p.port)
		since := b.ports[key]
		if since.IsZero() {
			since = now
		}
		seen[key] = since
		ports = append(ports, M{"pid": p.pid, "port": p.port, "address": p.address, "protocol": "tcp", "first_seen_at": since})
		if !described[p.pid] {
			described[p.pid] = true
			if _, info := b.describeProcess(p.pid); info != nil {
				processes = append(processes, info)
			}
		}
	}
	b.ports = seen
	response["ports"], response["processes"], response["status"] = ports, processes, status
	return response
}
