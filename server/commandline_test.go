package main

import (
	"slices"
	"testing"
)

func TestParseCommandLine(t *testing.T) {
	c, err := parseCommandLine([]string{"run", "-s", "work", "--split=right", "--wait", "-L", "8080", "--env", "A=b", "--", "ls", "-l"})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(c.args, []string{"run"}) || !slices.Equal(c.cmd, []string{"ls", "-l"}) {
		t.Fatalf("words: %q %q", c.args, c.cmd)
	}
	if c.options["-s"] != "work" || c.options["--split"] != "right" || c.options["--wait"] != "true" {
		t.Fatalf("options: %v", c.options)
	}
	if len(c.forwards) != 1 || c.forwards[0] != (forwardSpec{false, "8080"}) || c.env["A"] != "b" {
		t.Fatalf("repeatable flags: %v %v", c.forwards, c.env)
	}
	if _, err := parseCommandLine([]string{"run", "--split"}); err == nil {
		t.Fatal("a value flag at the end was accepted without its value")
	}
}

// A flag with suggested values must consume a value, or the shell would
// offer a word the parser then reads as a positional argument.
func TestCompletedValueFlagsTakeValues(t *testing.T) {
	for flag := range completionValues {
		if !valueFlags[flag] {
			t.Errorf("%s has completion values but is not in valueFlags", flag)
		}
	}
}
