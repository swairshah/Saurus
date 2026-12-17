package main

import "slices"

const desktopDefaultSource = "saurus-mac"

// The public API returns a resolved keymap in priority order. The Mac
// shortcut editor starts with its own defaults and replays edits in the
// opposite order. Preserve both the key path and the action, since two
// contextual commands can share one stroke.
func publicKeyConfig(result, params M) M {
	actions := M{}
	rows := asMaps(result, "actions")
	for _, a := range rows {
		if str(a, "kind") == "lua" && str(a, "name") != "" {
			actions[str(a, "name")] = a
		}
	}
	config := M{"actions": actions, "block_actions": paletteActions(rows)}
	layer := findRow(params, "defaults", "name", desktopDefaultSource)
	if layer == nil {
		// Saved hosts can provide actions, but only This Mac defines shortcuts.
		return config
	}

	var steps []M
	modes := M{}
	for _, mode := range asMaps(result, "modes") {
		name := str(mode, "name")
		modes[name] = fields(mode, "exclusive")
		for _, keys := range list(mode, "blocked") {
			steps = append(steps, M{"op": "remove", "mode": name, "keys": keys})
		}
	}
	identity := func(row M) string {
		return string(encoded([]any{str(row, "mode"), row["keys"], str(row, "action")}))
	}
	remaining := map[string]bool{}
	bindings := asMaps(result, "bindings")
	for _, row := range bindings {
		if str(row, "source") == desktopDefaultSource {
			remaining[identity(row)] = true
		}
	}
	for _, row := range asMaps(layer, "bindings") {
		if !remaining[identity(row)] {
			step := fields(row, "keys mode action")
			step["op"] = "remove"
			steps = append(steps, step)
		}
	}
	for _, row := range slices.Backward(bindings) {
		if str(row, "source") != desktopDefaultSource {
			step := fields(row, "keys mode action args")
			step["op"] = "bind"
			steps = append(steps, step)
		}
	}
	config["key_steps"] = steps
	config["modes"] = modes
	if version := obj(result, "config"); len(version) > 0 {
		config["key_revision"] = string(encoded(fields(version, "instance_id generation hash")))
	}
	return config
}
