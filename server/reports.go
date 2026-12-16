package main

import (
	"strconv"
	"strings"
	"time"

	"github.com/charmbracelet/x/vt"
)

// OSC 9 carries both iTerm notifications and ConEmu progress reports.
// Keep progress local to this terminal parser, independent of OSC 7501
// program status. A clear without a preceding report produces no event.
func registerTerminalReports(screen *vt.Emulator, emit func(string, M), progress func(M)) {
	active := false
	screen.RegisterOscHandler(9, func(raw []byte) bool {
		body, ok := strings.CutPrefix(string(raw), "9;")
		if !ok {
			return false
		}
		report, ok := strings.CutPrefix(body, "4;")
		if !ok || len(report) == 0 || report[0] < '0' || report[0] > '4' {
			emit("desktop_notification", M{"title": "", "body": body})
			return true
		}
		state := [...]string{"remove", "set", "error", "indeterminate", "pause"}[report[0]-'0']
		if state == "remove" && !active {
			return true
		}
		active = state != "remove"
		payload := M{"state": state}
		if active && state != "indeterminate" {
			if raw, ok := strings.CutPrefix(report[1:], ";"); ok {
				if n, err := strconv.ParseUint(raw, 10, 64); err == nil {
					payload["progress"] = int(min(n, 100))
				}
			} else if state == "set" {
				payload["progress"] = 0
			}
		}
		progress(payload)
		return true
	})
	screen.RegisterOscHandler(777, func(raw []byte) bool {
		msg, ok := strings.CutPrefix(string(raw), "777;notify;")
		title, body, split := strings.Cut(msg, ";")
		if !ok || !split {
			return false
		}
		emit("desktop_notification", M{"title": title, "body": body})
		return true
	})
}

// Keep the leading and most recent updates during a rapid progress burst.
// Both the terminal parser and the delayed callback run under the server
// lock. An old timer must never publish into a restarted terminal.
func (d *Server) progressReporter(b *Block, emit func(string, M)) func(M) {
	const interval = 100 * time.Millisecond
	screen := b.vt
	var last time.Time
	var pending M
	return func(report M) {
		if pending != nil {
			pending = report
			return
		}
		delay := interval - time.Since(last)
		if delay <= 0 {
			last = time.Now()
			emit("progress_report", report)
			return
		}
		pending = report
		time.AfterFunc(delay, func() {
			d.Lock()
			defer d.Unlock()
			if !b.closed && !b.Exited && !b.held && !d.stopping && b.vt == screen {
				last = time.Now()
				emit("progress_report", pending)
			}
			pending = nil
		})
	}
}
