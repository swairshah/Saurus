//go:build ghostty && cgo

package main

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestCompletionPreview(t *testing.T) {
	for _, scenario := range []string{"accept", "ignored", "stale", "resized", "overflow", "released", "legacy", "history", "dense", "partial"} {
		t.Run(scenario, func(t *testing.T) {
			f := setup(t)
			bid := f.create()
			f.d.Lock()
			b := f.d.blocks[bid]
			sid := b.Session
			f.p.offerPreviews = scenario != "legacy"
			f.d.Unlock()
			watch := func(selected, token string) {
				f.call("saurus.watch", M{"blocks": []string{bid}, "prefetch_session_id": selected,
					"sizes":            M{bid: M{"cols": 80, "rows": 24}},
					"defer_background": true, "notify_paused": true, "completion_preview": token})
			}
			watch("elsewhere", "")
			f.terminalFrame("replay")
			write := func(data []byte, finish bool) {
				f.d.Lock()
				defer f.d.Unlock()
				b.writeVT(data)
				b.writeEmulator(data)
				f.d.output(b, data)
				if finish {
					f.d.previewCompletion(b)
				}
			}
			burst := bytes.Repeat([]byte("background\r\n"), 900)
			switch scenario {
			case "history":
				burst = bytes.Repeat([]byte("log\r\n"), maxCompletionRows+1)
			case "dense":
				burst = bytes.Repeat([]byte("X"), completionPreviewLimit+100)
			case "partial":
				burst = append(burst, '\033', '[')
			}
			write(burst, true)
			f.terminalFrame("saurus.background_output")
			if scenario == "legacy" || scenario == "history" || scenario == "dense" || scenario == "partial" {
				f.terminalFrame("")
				watch(sid, "")
				f.terminalFrame("replay")
				return
			}
			var frame struct {
				Type, Token string
				Data        []byte
			}
			select {
			case raw := <-f.p.out:
				if err := json.Unmarshal(raw, &frame); err != nil || frame.Type != "saurus.completion_preview" ||
					frame.Token == "" || !bytes.Contains(frame.Data, []byte("background")) {
					t.Fatalf("invalid preview %s: %v", frame.Type, err)
				}
			default:
				t.Fatal("missing preview")
			}
			watch("third", "")
			write([]byte("prompt \xe7"), false)
			write([]byte("\x95\x8c"), false)
			f.terminalFrame("")
			switch scenario {
			case "ignored":
				frame.Token = ""
			case "stale":
				frame.Token += "-old"
			case "resized":
				f.call("block.method", M{"block_id": bid, "method": "resize", "args": M{"cols": 100, "rows": 24}})
			case "overflow":
				write(make([]byte, backgroundOutputLimit), false)
				f.terminalFrame("saurus.preview_expired")
			case "released":
				f.call("saurus.watch", M{})
			}
			watch(sid, frame.Token)
			if scenario == "accept" {
				if tail := f.terminalFrame("deferred"); string(tail) != "prompt 界" {
					t.Fatalf("wrong prompt after preview: %q", tail)
				}
			} else if data := f.terminalFrame("replay"); !bytes.Contains(data, []byte("prompt")) {
				t.Fatal("recovery lost the prompt")
			}
			watch(sid, frame.Token)
			f.terminalFrame("")
			write([]byte("live"), false)
			if data := f.terminalFrame("output"); string(data) != "live" {
				t.Fatal("live stream did not resume")
			}
		})
	}
}
