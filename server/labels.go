package main

import (
	"crypto/sha256"
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"
)

const maxClientLabelBytes = 64

// An initial label is advisory. A client can still connect with a long
// computer name, but an explicit rename must either fit or fail unchanged.
func initialClientLabel(label string) string {
	label = strings.TrimSpace(label)
	if len(label) > maxClientLabelBytes {
		end := maxClientLabelBytes
		for !utf8.RuneStart(label[end]) {
			end--
		}
		label = label[:end]
	}
	if strings.IndexFunc(label, unicode.IsControl) >= 0 {
		return ""
	}
	return label
}

func clientLabel(input any) (string, error) {
	const prefix = "client set label request: "
	label, ok := input.(string)
	if !ok && input != nil {
		return "", badRequest(prefix + "label must be a string")
	}
	label = strings.TrimSpace(label)
	if len(label) > maxClientLabelBytes {
		return "", badRequest(prefix + "label must be at most 64 bytes")
	}
	for _, r := range label {
		if unicode.IsControl(r) {
			return "", badRequest(fmt.Sprintf(prefix+"label contains control character %U", r))
		}
	}
	return label, nil
}

func normalizedLabel(p M, key string) (string, error) {
	label, ok := p[key].(string)
	if !ok && p[key] != nil {
		return "", badRequest("label must be a string")
	}
	label = strings.TrimSpace(label)
	if utf8.RuneCountInString(label) > 128 {
		return "", badRequest("label must be at most 128 characters")
	}
	for _, r := range label {
		if unicode.IsControl(r) {
			return "", badRequest(fmt.Sprintf("label contains control character %U", r))
		}
	}
	return label, nil
}

func defaultLabel(kind, id string) string {
	return kind + " " + id[max(0, len(id)-8):]
}

// Keep these lists in fixed order. The ID recovers the same default after
// renames, undo and server restarts, even for a session created with a label.
var namePrefixes = strings.Fields(`amber azure bright brisk calm clear cool coral
	crimson dawn deep dusty early electric fair fern frost gentle golden green
	hazy indigo jade late light lilac lime lunar mellow misty moss navy
	ocean pale peach pearl pink polar quiet red rose royal ruby sage
	sandy scarlet silver sky slate snowy soft solar spring still stormy summer
	sunny swift teal twilight velvet warm white wild`)
var nameSuffixes = strings.Fields(`acorn alder ash aspen bay beach birch bloom
	breeze brook cedar cherry cliff cloud coast cove creek dune elm ember
	field fir forest frost garden glade grove harbor hill iris island lake
	leaf lily maple marsh meadow mint moon oak olive orchard otter palm
	pine plum pond prairie rain reef ridge river rock shore sky snow
	spark star stone stream tide valley willow wind`)

func defaultSessionName(id string) string {
	hash := sha256.Sum256([]byte(id))
	return namePrefixes[int(hash[0])%len(namePrefixes)] + "-" + nameSuffixes[int(hash[1])%len(nameSuffixes)]
}

func (d *Server) freshSessionID() string {
	used := make(map[string]bool, 2*len(d.Sessions))
	for _, session := range d.Sessions {
		used[session.Label] = true
		used[defaultSessionName(session.ID)] = true
	}
	for range 32 {
		sid := id("session")
		if !used[defaultSessionName(sid)] {
			return sid
		}
	}
	// Sessions are addressed by ID even if all word pairs are in use.
	return id("session")
}
