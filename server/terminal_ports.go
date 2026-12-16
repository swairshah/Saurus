package main

import (
	"context"
	"maps"
	"os"
	"slices"
	"time"
)

type terminalListener struct {
	pid, port int
	address   string
}

const maxPortProcesses = 256
const portBatchLimit = 16

type listenerResult struct {
	listeners []terminalListener
	status    string
}

// Direct ports queries and asynchronous reports share first-seen times.
// A direct read must not consume the next transition for Lua listeners.
type portWatch struct {
	current, published map[terminalListener]time.Time
	status             string
	next               time.Time
	interval           time.Duration
	issued, applied    uint64
}

type portJob struct {
	block  *Block
	pid    int
	pty    *os.File
	serial uint64
}

func (b *Block) portJob() portJob {
	b.ports.issued++
	return portJob{b, b.PID, b.pty, b.ports.issued}
}

func (job portJob) valid(d *Server) bool {
	b := job.block
	return d.blocks[b.ID] == b && b.pty == job.pty && b.PID == job.pid && !b.Exited && !b.closed
}

func emptyPorts() M {
	return M{"status": "unsupported", "ports": []M{}, "processes": []M{}}
}

// Called with the server lock. Never hold up input or PTY output during an OS query.
func (d *Server) listeningPorts(b *Block) M {
	if b.Exited || b.PID <= 0 || b.pty == nil {
		return emptyPorts()
	}
	job := b.portJob()
	var results map[int]listenerResult
	func() {
		d.Unlock()
		defer d.Lock()
		ctx, cancel := context.WithTimeout(context.Background(), 1200*time.Millisecond)
		defer cancel()
		results = readTerminalListeners(ctx, []int{job.pid})
	}()
	if !job.valid(d) {
		return emptyPorts()
	}
	return job.snapshot(results[job.pid], false)
}

func (job portJob) snapshot(result listenerResult, polling bool) M {
	b := job.block
	w := &b.ports
	if result.status == "" || result.status == "unsupported" {
		if polling {
			return nil
		}
		return emptyPorts()
	}
	listeners := result.listeners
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
	truncated := len(listeners) > maxPortProcesses
	if truncated {
		listeners = listeners[:maxPortProcesses]
		result.status = "partial"
	}
	now := time.Now().UTC().Truncate(time.Second)
	seen := make(map[terminalListener]time.Time, len(listeners))
	for _, p := range listeners {
		since := w.current[p]
		if since.IsZero() {
			since = now
		}
		seen[p] = since
	}
	// An older worker may finish after a newer interactive read.
	if job.serial > w.applied {
		w.current, w.applied = seen, job.serial
	} else if polling {
		return nil
	}
	if polling {
		changed := !maps.Equal(seen, w.published) || w.status != "" && w.status != result.status
		w.status, w.published = result.status, seen
		if !changed {
			return nil
		}
	}
	described := map[int]bool{}
	ports, processes := []M{}, []M{}
	for _, p := range listeners {
		ports = append(ports, M{"pid": p.pid, "port": p.port, "address": p.address, "protocol": "tcp", "first_seen_at": seen[p]})
		if !described[p.pid] {
			described[p.pid] = true
			if _, info := b.describeProcess(p.pid); info != nil {
				processes = append(processes, info)
			}
		}
	}
	response := M{"ports": ports, "processes": processes, "status": result.status}
	if truncated {
		response["truncated"] = true
	}
	return response
}

func (d *Server) watchesPorts(b *Block) bool {
	if d.stopping || b.Creator != terminal || b.pty == nil || b.PID <= 0 || b.Exited || b.held || b.closed {
		return false
	}
	if d.config != nil && d.config.watchPorts {
		return true
	}
	for _, peer := range d.peers {
		if peer.scope == "all" || peer.attached[b.Session] {
			return true
		}
	}
	for script := range d.scripts {
		if script.eventSession == "" || script.eventSession == b.Session {
			return true
		}
	}
	return false
}

func (d *Server) monitorPorts(ctx context.Context) {
	tick := time.NewTicker(500 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-tick.C:
			d.scanPorts(ctx, now)
		}
	}
}

// A single bounded poller serves all subscribers. Check new jobs and changes
// promptly, then back off for quiet shells. Prefer the most overdue PTYs.
func (d *Server) scanPorts(ctx context.Context, now time.Time) {
	d.Lock()
	var due []*Block
	for _, b := range d.blocks {
		if !d.watchesPorts(b) {
			b.ports.next = time.Time{}
			b.ports.interval = 0
			continue
		}
		// Ticker timestamps can be a few microseconds early. Avoid skipping a
		// whole interval when a deadline falls exactly on the next tick.
		if !now.Add(time.Millisecond).Before(b.ports.next) {
			due = append(due, b)
		}
	}
	slices.SortFunc(due, func(a, b *Block) int { return a.ports.next.Compare(b.ports.next) })
	var jobs []portJob
	var pids []int
	for _, b := range due[:min(len(due), portBatchLimit)] {
		jobs = append(jobs, b.portJob())
		pids = append(pids, b.PID)
	}
	d.Unlock()
	if len(jobs) == 0 {
		return
	}
	readCtx, cancel := context.WithTimeout(ctx, 1200*time.Millisecond)
	defer cancel()
	results := readTerminalListeners(readCtx, pids)
	d.Lock()
	defer d.Unlock()
	for _, job := range jobs {
		b := job.block
		if !job.valid(d) || !d.watchesPorts(b) || ctx.Err() != nil {
			continue
		}
		w := &b.ports
		w.interval = min(max(w.interval*2, time.Second), 30*time.Second)
		if len(w.current) > 0 {
			w.interval = min(w.interval, 4*time.Second)
		}
		if readCtx.Err() == nil {
			if payload := job.snapshot(results[job.pid], true); payload != nil {
				w.interval = time.Second
				d.terminalEvents(b)("ports_changed", payload)
			}
		}
		w.next = now.Add(w.interval)
	}
}
