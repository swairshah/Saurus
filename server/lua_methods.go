package main

import "strings"

// The Lua helpers expose a smaller set of suggestions than the wire API.
// This is only consulted after a server rejects a call, so new methods on
// a newer server still work with an older client.
func luaMethodError(method string, script bool) string {
	prefix, name, _ := strings.Cut(method, ".")
	best, score := "", 3
	for full, target := range controlMethods {
		group, candidate, _ := strings.Cut(full, ".")
		if group != prefix {
			continue
		}
		switch full {
		case "session.attach", "session.detach":
			if !script {
				continue
			}
		case "session.move", "session.transfer_window", "session.destroy":
			continue
		case "client.perform", "client.inspect", "client.set_label", "client.undo_close":
		default:
			if !target.session {
				continue
			}
		}
		if name == candidate {
			return "" // A known helper missing on an older server returns nil, err.
		}
		d := spellingDistance(name, candidate)
		if d == 2 && len(candidate) <= 4 {
			continue
		}
		if d < score || d == score && candidate < best {
			best, score = candidate, d
		}
	}
	message := method + ": no such method"
	if best != "" {
		message += ". Did you mean " + best + "?"
	}
	return message
}

// Count insertions, deletions, substitutions and adjacent transpositions
// in ASCII method names. Distances above two never produce a suggestion.
func spellingDistance(name, candidate string) int {
	if len(name) > len(candidate)+2 || len(candidate) > len(name)+2 {
		return 3
	}
	width := len(candidate) + 1
	rows := make([]int, 3*width)
	older, prev, row := rows[:width], rows[width:2*width], rows[2*width:]
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(name); i++ {
		row[0] = i
		for j := 1; j < width; j++ {
			cost := 0
			if name[i-1] != candidate[j-1] {
				cost = 1
			}
			row[j] = min(row[j-1]+1, prev[j]+1, prev[j-1]+cost)
			if i > 1 && j > 1 && name[i-2] == candidate[j-1] && name[i-1] == candidate[j-2] {
				row[j] = min(row[j], older[j-2]+1)
			}
		}
		older, prev, row = prev, row, older
	}
	return prev[len(candidate)]
}
