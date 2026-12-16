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
	receipts []writeReceipt
	preview  *prefetchedPane
	launch   string
	divider  string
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
