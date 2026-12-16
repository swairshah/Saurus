package main

import (
	"fmt"

	"github.com/gorilla/websocket"
)

const sendKeyHelp = `Usage: saurus send-key [-s SESSION] [-w WINDOW] [-b BLOCK] [--action ACTION] KEY ...

Send keys through the target's shortcuts using a US keyboard layout.
Each key uses binding syntax, for example ctrl+c, shift+1 or 'alt+[KeyY]'.
By default each key is pressed and released. Use --action press, repeat or
release to send one event per key. Use block call input for direct PTY input.`

type keyBatch struct {
	keys    []inputKey
	actions []string
}

// Validate the entire command before any callbacks run or PTY bytes are sent.
func parseSendKeys(args []string, options map[string]string) (keyBatch, error) {
	var batch keyBatch
	if _, ok := options["-a"]; ok {
		return batch, fmt.Errorf("unknown shorthand flag: 'a' in -a")
	}
	if len(args) == 0 {
		return batch, fmt.Errorf("requires at least 1 arg(s), only received 0")
	}
	batch.actions = []string{"press", "release"}
	if action, ok := options["--action"]; ok {
		switch action {
		case "press", "repeat", "release":
			batch.actions = []string{action}
		default:
			return batch, fmt.Errorf("unknown key action %q", action)
		}
	}
	for _, arg := range args {
		k, err := parseInputKey(arg)
		if err != nil {
			return keyBatch{}, fmt.Errorf("invalid key %q: %w", arg, err)
		}
		batch.keys = append(batch.keys, k)
	}
	return batch, nil
}

func (batch keyBatch) send(c *websocket.Conn, sid, wid, bid string) error {
	target, err := cliTarget(c, bid, "block", sid, wid)
	if err != nil {
		return err
	}
	sid, bid = str(target, "session_id"), str(target, "block_id")
	if _, err = rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return err
	}
	// Resolve once. A Lua binding may change the focused block mid-sequence.
	payload := M{"session_id": sid, "block_id": bid}
	if _, err = rpc(c, "session.describe_block", payload); err != nil {
		return err
	}
	for _, key := range batch.keys {
		for _, action := range batch.actions {
			payload["key"] = key.event(action)
			if _, err = rpc(c, "client.key", payload); err != nil {
				return err
			}
		}
	}
	return nil
}
