package main

import (
	"encoding/json"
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
