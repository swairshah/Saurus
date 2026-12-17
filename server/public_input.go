package main

import (
	"encoding/json"
	"slices"
	"strings"
)

type writeReceipt struct {
	id    any
	bytes int
}

type pendingWrite struct {
	ordered  bool
	typing   bool
	receipts []writeReceipt
	preview  *prefetchedPane
	launch   string
	divider  string
	tab      *tabEdit
}

// Only a live terminal can use the terminal resize action. In particular,
// a plugin block may provide its own method named resize. The initial
// measurement still travels with the watch and the ownership request.
func (d *publicDesktop) orderedInput(p M, watchedSID string) bool {
	if !d.orderedWrites {
		return false
	}
	bid := str(p, "block_id")
	switch str(p, "method") {
	case "write":
		return watchedSID != "" || d.background[bid].paused || str(p, "creator_name") == terminal
	case "input":
		// Keep a scripted key or paste as one atomic action in the
		// same queue as typed bytes. Only target a watched terminal.
		return d.orderedParts && bid != "" && watchedSID != "" &&
			first(str(p, "session_id"), watchedSID) == watchedSID
	case "resize":
		return d.orderedResizes && d.streams[bid] != nil &&
			first(str(p, "session_id"), watchedSID) == watchedSID
	}
	return false
}

// Absolute ratios for distinct splits are independent of each other
// and of PTY measurements. Keep requests for the same split serialized.
// A resize with a relative delta or no attached view takes the normal path.
func liveDivider(views map[string]M, sid string, p M) M {
	if sid == "" || first(str(p, "session_id"), sid) != sid || str(p, "split_id") == "" ||
		p["before_block_id"] != nil || p["ratio"] == nil || p["delta"] != nil {
		return nil
	}
	bid := str(p, "block_id")
	w := windowFor(views[sid], bid)
	if w == nil {
		return nil
	}
	args, err := resizeArguments(w, bid, p)
	if err != nil {
		return nil
	}
	args["session_id"] = sid
	return args
}

func canPassDivider(split string, writes map[string]pendingWrite) bool {
	for _, w := range writes {
		if w.launch != "" || w.divider == split || !w.ordered && w.divider == "" {
			return false
		}
	}
	return true
}

// AppKit measures the original half of a split before the new view is
// ready. Its outstanding resize must not block the new pane's measurement.
// Preserve every other write barrier, including a second resize.
func canPassWrites(method string, p M, ordered bool, writes map[string]pendingWrite) bool {
	for _, w := range writes {
		if w.tab != nil {
			return false
		}
		if w.launch == "" {
			if !ordered {
				return false
			}
			continue
		}
		if method == "saurus.watch" && len(obj(obj(p, "sizes"), w.launch)) != 0 && slices.Contains(list(p, "blocks"), any(w.launch)) {
			continue
		}
		if str(p, "block_id") != w.launch || !ordered && !(method == "block.method" && str(p, "method") == "set_theme") {
			return false
		}
	}
	return true
}

// Send the first keystroke immediately. Join only consecutive writes
// already waiting for the same pane. Never cross a control operation.
func collectWrites(msg, args M, incoming <-chan M, deferred chan<- M) []writeReceipt {
	p := obj(msg, "payload")
	bid := str(p, "block_id")
	first := str(obj(args, "args"), "data")
	if str(p, "method") != "write" || bid == "" || first == "" || len(incoming) == 0 {
		return nil
	}
	var text strings.Builder
	text.WriteString(first)
	receipts := []writeReceipt{{msg["id"], len(first)}}
	for len(incoming) > 0 && text.Len() < 64<<10 {
		next := <-incoming
		payload := obj(next, "payload")
		if str(next, "method") == "block.method" && str(payload, "method") == "write" &&
			str(payload, "block_id") == bid && str(payload, "session_id") == str(p, "session_id") {
			wire, err := blockParameters("", bid, payload)
			data := str(obj(wire, "args"), "data")
			if err == nil && len(data) > 0 && text.Len()+len(data) <= 64<<10 {
				text.WriteString(data)
				receipts = append(receipts, writeReceipt{next["id"], len(data)})
				continue
			}
		}
		deferred <- next
		break
	}
	if len(receipts) == 1 {
		return nil
	}
	args["args"] = M{"data": text.String()}
	return receipts
}

func acknowledgeWrites(enc *json.Encoder, reply M, receipts []writeReceipt) error {
	n := int(num(obj(reply, "payload"), "bytes_written", 0))
	for _, receipt := range receipts {
		reply["id"] = receipt.id
		if reply["error"] == nil {
			written := min(n, receipt.bytes)
			reply["payload"] = M{"bytes_written": written}
			n -= written
		}
		if err := enc.Encode(reply); err != nil {
			return err
		}
	}
	return nil
}

// A full-screen split gets an interactive watch just after focus or resume.
// Only a reactivation of the existing set qualifies. A new size, a release
// or a session switch must remain a barrier to later input.
func (d *publicDesktop) liveSelection(method string, p M, mounting *mountBatch) bool {
	switch method {
	case "session.focus_block":
		bid := str(p, "block_id")
		s := d.streams[bid]
		return s != nil && d.background[bid].session == "" && first(str(p, "session_id"), s.sid) == s.sid
	case "saurus.watch":
		if len(list(p, "take_blocks")) > 0 {
			// The tab's claim must be on the wire before its first key.
			return false
		}
		bid := str(p, "interactive")
		sid := str(p, "prefetch_session_id")
		if d.streams[bid] == nil {
			// The previous watch already selected this session. Its data
			// socket is still opening, so prefetch hasn't started yet.
			if sid == "" || mounting == nil || mounting.session != sid || mounting.restoringSession(bid) != sid {
				return false
			}
		} else if sid != d.previewSession {
			return false
		}
		return d.background[bid].session == "" && d.watched[bid] && d.sameWatch(p)
	}
	return false
}

func (d *publicDesktop) sameWatch(p M) bool {
	blocks := list(p, "blocks")
	if len(obj(p, "sizes")) != 0 || len(blocks) != len(d.watched) {
		return false
	}
	seen := make(map[string]bool, len(blocks))
	for _, v := range blocks {
		b, _ := v.(string)
		if !d.watched[b] || seen[b] {
			return false
		}
		seen[b] = true
	}
	return true
}

// A continuous stream of addressed keys must not starve focus or a
// full-screen grid check. In particular, still wait for earlier resizes.
func canDispatchSelection(writes map[string]pendingWrite) bool {
	for _, w := range writes {
		if !w.typing {
			return false
		}
	}
	return true
}
