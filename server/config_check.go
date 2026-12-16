package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// Load trusted Lua using the same runtime as reload, but with no connection,
// active session, or reference to the running server's configuration.
func configReport(file string) (M, error) {
	file, err := filepath.Abs(file)
	if err != nil {
		return nil, err
	}
	_, statErr := os.Stat(file)
	exists := !os.IsNotExist(statErr)
	r := newRuntimeAt(&Server{}, file)
	defer r.L.Close()
	defer r.finishWork()
	if exists {
		err = r.loadFile(file)
	}
	actions := []M{}
	value, metaErr := r.invoke("_metadata")
	r.meta, _ = value.(M)
	r.finishSettings()
	diagnostics := r.diagnostics
	if err == nil {
		err = metaErr
	}
	keysErr := r.readKeys()
	if err == nil {
		err = keysErr
	}
	if err != nil {
		diagnostics = append(diagnostics, M{"severity": "error", "message": err.Error()})
	}
	binds, removals := 0, 0
	modes := maps.Clone(obj(r.meta, "modes"))
	for _, step := range asMaps(r.keys, "steps") {
		switch str(step, "op") {
		case "bind", "duplicate":
			binds++
		case "remove":
			removals++
			// A removal for a specific key belongs to a mode even if
			// that mode no longer has a binding in rex.modes().
			if name := str(step, "mode"); name != "" && str(step, "key") != "" {
				modes[name] = true
			}
		}
	}
	for _, entry := range asMaps(r.keys, "actions") {
		name := str(entry, "name")
		spec := maps.Clone(obj(obj(r.meta, "actions"), name))
		if spec == nil {
			continue
		}
		spec["name"], spec["source"], spec["kind"] = name, entry["source"], "lua"
		actions = append(actions, spec)
	}
	settings, removed := r.resume.settings, r.resume.removed
	rules, omitted := r.resume.active, r.resume.omitted
	report := M{"path": file, "exists": exists, "bindings": binds, "removals": removals, "modes": len(modes),
		"settings": settings, "removed_settings": removed, "settings_incomplete": err != nil, "actions": actions,
		"resume_rules": rules, "resume_rules_omitted": omitted, "diagnostics": diagnostics}
	if err == nil {
		if pluginErr := r.readPlugins(file); pluginErr != nil {
			diagnostics = append(diagnostics, M{"severity": "error", "message": pluginErr.Error()})
			report["diagnostics"] = diagnostics
		} else if len(r.plugins) > 0 {
			rows := []M{}
			for _, k := range slices.Sorted(maps.Keys(r.plugins)) {
				rows = append(rows, r.plugins[k].summary())
			}
			report["plugins"] = rows
		}
	}
	if hasErrors(diagnostics) {
		return report, fmt.Errorf("the configuration has errors")
	}
	return report, nil
}

func checkConfig(file string, asJSON bool) error {
	report, err := configReport(first(file, configPath()))
	if report == nil {
		return err
	}
	if asJSON {
		fmt.Println(string(encoded(report)))
		return err
	}
	settings := slices.DeleteFunc(slices.Clone(report["settings"].([]M)), func(row M) bool { return strings.HasPrefix(str(row, "key"), "resume.trust.") })
	fmt.Printf("path: %s\nexists: %s\nbindings: %v\nremovals: %v\nmodes: %v\nactions: %d\nsettings: %d\n", str(report, "path"), map[bool]string{true: "yes", false: "no"}[flag(report, "exists", false)], report["bindings"], report["removals"], report["modes"], len(report["actions"].([]M)), len(settings))
	for _, s := range settings {
		fmt.Printf("  %s = %s (%s)\n", s["key"], encoded(s["value"]), s["source"])
	}
	printRules(report)
	if plugins, ok := report["plugins"].([]M); ok {
		for _, s := range plugins {
			fmt.Printf("plugin %s %s (disabled=%t, %s)\n", s["name"], s["program"], s["disabled"], s["source"])
		}
	}
	for _, d := range report["diagnostics"].([]M) {
		fmt.Printf("%s %s: %s\n", d["severity"], str(d, "source"), d["message"])
	}
	return err
}
