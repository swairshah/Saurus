package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	lua "github.com/yuin/gopher-lua"
	"github.com/yuin/gopher-lua/parse"
)

// Keep a failing module's path in the message so tools can identify it.
// Errors in the entry file have a separate source, like declaration errors.
func configFailure(file string, err error) M {
	result := M{"severity": "error", "message": strings.TrimSpace(err.Error())}
	api, ok := err.(*lua.ApiError)
	if !ok {
		return result
	}
	if problem, ok := api.Cause.(*parse.Error); ok {
		if problem.Pos.Line > 0 {
			result["source"] = fmt.Sprintf("%s:%d", filepath.Base(file), problem.Pos.Line)
			result["message"] = fmt.Sprintf("%s near '%s'", problem.Message, problem.Token)
		}
		return result
	}
	message := api.Object.String()
	if rest, ok := strings.CutPrefix(message, file+":"); ok {
		line, detail, found := strings.Cut(rest, ": ")
		if n, e := strconv.Atoi(line); found && e == nil && n > 0 {
			result["source"] = filepath.Base(file) + ":" + line
			message = detail
		}
	}
	result["message"] = strings.Join(strings.Fields(message), " ")
	return result
}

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
	if err == nil {
		err = metaErr
	}
	keysErr := r.readKeys()
	diagnostics := r.diagnostics
	if err == nil {
		err = keysErr
	}
	// A failed load retains counts and partial settings for diagnosis, but
	// none of its actions can be installed. Recoverable declarations differ.
	if err != nil {
		diagnostics = append(diagnostics, configFailure(file, err))
	} else {
		for _, entry := range asMaps(r.keys, "actions") {
			name := str(entry, "name")
			spec := maps.Clone(obj(obj(r.meta, "actions"), name))
			if spec == nil {
				continue
			}
			spec["name"], spec["source"], spec["kind"] = name, entry["source"], "lua"
			actions = append(actions, spec)
		}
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
	if flag(report, "settings_incomplete", false) {
		fmt.Println("  Loading stopped early. Only settings read before the error are shown.")
	}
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
		where := str(d, "source")
		if where != "" {
			where = " " + where
		}
		fmt.Printf("%s%s: %s\n", d["severity"], where, d["message"])
	}
	return err
}
