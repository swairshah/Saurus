package main

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestCoalesceQueuedTerminalWrites(t *testing.T) {
	request := func(id, bid, text string) M {
		return M{"id": id, "method": "block.method", "payload": M{"method": "write", "block_id": bid, "args": M{"data": text}}}
	}
	first := request("first", "a", "π")
	next := request("second", "a", "")
	obj(next, "payload")["args"] = M{"base64": "55WM"}
	for _, barrier := range []M{request("other", "b", "x"), {"method": "saurus.watch"}, {"method": "block.method", "payload": M{"method": "resize", "block_id": "a"}}} {
		queue := make(chan M, 4)
		held := make(chan M, 1)
		queue <- next
		queue <- barrier
		queue <- request("after", "a", "y")
		args, _ := blockParameters("s", "a", obj(first, "payload"))
		receipts := collectWrites(first, args, queue, held)
		if str(obj(args, "args"), "data") != "π界" || len(receipts) != 2 || len(held) != 1 || len(queue) != 1 || !bytes.Equal(encoded(<-held), encoded(barrier)) {
			t.Fatal(args, receipts)
		}
		var out bytes.Buffer
		if err := acknowledgeWrites(json.NewEncoder(&out), M{"payload": M{"bytes_written": float64(5)}}, receipts); err != nil {
			t.Fatal(err)
		}
		dec := json.NewDecoder(&out)
		for _, want := range []writeReceipt{{"first", 2}, {"second", 3}} {
			var reply M
			if dec.Decode(&reply) != nil || reply["id"] != want.id || int(num(obj(reply, "payload"), "bytes_written", 0)) != want.bytes {
				t.Fatal(reply)
			}
		}
	}
}
