package main

import (
	"slices"
	"testing"
)

// A method listed twice would silently run only its first handler, and a
// catalog method with no handler would answer method_not_found.
func TestRequestTablesCoverTheCatalog(t *testing.T) {
	seen := map[string]int{}
	for _, table := range []map[string]handler{serverMethods, sessionMethods, blockMethods, windowMethods} {
		for name := range table {
			seen[name]++
		}
	}
	for name, count := range seen {
		if count > 1 {
			t.Errorf("%s is in %d request tables", name, count)
		}
	}
	// Server.call answers these before the tables are consulted, except
	// client.key, which Server.request handles once the block is known.
	elsewhere := []string{"client.action", "client.key", "client.perform", "client.set_script"}
	for name := range controlMethods {
		if seen[name] == 0 && !slices.Contains(elsewhere, name) {
			t.Errorf("catalog method %s has no handler", name)
		}
	}
	for _, name := range elsewhere {
		if seen[name] != 0 {
			t.Errorf("%s now has a table entry; remove it from this list", name)
		}
	}
}
