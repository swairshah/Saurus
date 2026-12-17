package main

import (
	"fmt"
	"os"
	"strings"
)

func commandSummary(words []any) string {
	var out []string
	for _, v := range words {
		switch v := v.(type) {
		case string:
			out = append(out, v)
		case []any:
			out = append(out, "<one of "+strings.Join(resumeWords(v), ", ")+">")
		case M:
			what := str(v, "match")
			switch what {
			case "any":
				what = "any argument"
			case "under":
				what = "path under " + str(v, "dir")
			}
			out = append(out, str(v, "prefix")+"<"+what+">")
		}
	}
	return strings.Join(out, " ")
}

func printRules(report M) {
	active := report["resume_rules"].([]M)
	fmt.Printf("resume rules: %d\n", len(active))
	if flag(report, "settings_incomplete", false) {
		fmt.Println("  These rules cannot grant trust until the configuration loads successfully.")
	}
	for _, entry := range active {
		name, source := str(entry, "name"), str(entry, "source")
		if flag(entry, "built_in", false) {
			source = "built in"
		}
		rule := obj(entry, "rule")
		changes, _ := entry["changes"].([]M)
		at := map[string]string{}
		for _, edit := range changes {
			at[strings.TrimPrefix(str(edit, "key"), "resume.trust."+name+".")] = " (" + str(edit, "source") + ")"
		}
		fmt.Printf("  %s (%s)\n    command: %s%s\n", name, source, commandSummary(list(rule, "command")), at["command"])
		for _, key := range []string{"dir", "except"} {
			values := strings.Join(resumeWords(rule[key]), ", ")
			if values == "" && at[key] != "" {
				if key == "dir" {
					values = "any directory"
				} else {
					values = "none"
				}
			}
			if values != "" {
				fmt.Printf("    %s: %s%s\n", key, values, at[key])
			}
		}
		flags := obj(rule, "flags")
		if rule["flags"] != nil {
			counts := map[string]int{}
			for _, value := range flags {
				word, _ := resumeFlag(value)
				counts[word]++
			}
			var totals []string
			if counts["keep"] > 0 {
				totals = append(totals, fmt.Sprintf("%d kept", counts["keep"]))
			}
			if counts["drop"] > 0 {
				totals = append(totals, fmt.Sprintf("%d dropped", counts["drop"]))
			}
			if len(totals) == 0 {
				totals = append(totals, "none may be given")
			}
			fmt.Printf("    flags: %s%s\n", strings.Join(totals, ", "), at["flags"])
		}
		if keys, ok := entry["kept_env"].([]string); ok {
			fmt.Printf("    env: keeps %s%s\n", strings.Join(keys, ", "), at["env"])
		}
		for _, edit := range changes {
			group, k, ok := strings.Cut(strings.TrimPrefix(str(edit, "key"), "resume.trust."+name+"."), ".")
			if !ok || group != "flags" && group != "env" {
				continue
			}
			action, count := resumeFlag(obj(rule, group)[k])
			text := map[string]string{"keep": "kept", "drop": "dropped"}[action]
			if flag(edit, "removed", false) {
				text = "removed"
			} else if text == "" {
				text = "refused"
			}
			text += map[string]string{"optional": ", takes an optional value", "one": ", takes 1 value", "many": ", takes any number of values"}[count]
			fmt.Printf("      %s %s (%s)\n", k, text, edit["source"])
		}
		if flag(rule, "detect", false) {
			note := ""
			if len(flags) == 0 {
				note = ", if started with no flags"
			}
			fmt.Printf("    detect: resumes without a report%s%s\n", note, at["detect"])
		}
		if rule["run"] != nil {
			fmt.Printf("    run: %s%s\n", commandSummary(list(rule, "run")), at["run"])
		}
	}
	omitted := report["resume_rules_omitted"].([]M)
	if len(omitted) == 0 {
		return
	}
	fmt.Println("  not in force:")
	var disabled []string
	var offAt string
	for _, entry := range omitted {
		switch entry["reason"] {
		case "defaults_off":
			disabled = append(disabled, str(entry, "name"))
			offAt = str(entry, "source")
		case "removed":
			fmt.Printf("    %s removed at %s\n", entry["name"], entry["source"])
		default:
			fmt.Printf("    %s ignored at %s\n", entry["name"], entry["source"])
		}
	}
	if n := len(disabled); n > 0 {
		names := disabled[0]
		if n > 1 {
			names = strings.Join(disabled[:n-1], ", ") + " and " + disabled[n-1]
		}
		fmt.Printf("    %s off because resume.defaults is false at %s\n", names, offAt)
	}
}

// The local restart review needs pane identity and eligibility, never a
// launch command, transcript path, environment, prompt or conversation ID.
// Read the same decisions used by save() in session order under the lock.
func (d *Server) restorePreview() M {
	rows := []M{}
	enabled := !d.opts.noRestore && os.Geteuid() != 0
	for _, session := range d.Sessions {
		for _, b := range session.allBlocks() {
			if b.Creator != terminal || b.closed || b.held || b.Exited {
				continue
			}
			name := str(b.resumeView, "program")
			if name == "" {
				switch b.StatusApp {
				case "claude-code":
					name = "claude"
				case "codex", "pi":
					name = b.StatusApp
				default:
					continue
				}
			}
			ready := enabled && d.configError == "" && b.restart != nil
			row := M{"block_id": b.ID, "session_id": session.ID, "program": name, "ready": ready}
			if !ready {
				switch {
				case !enabled:
					row["reason"] = "disabled"
				case d.configError != "":
					row["reason"] = "config_error"
				default:
					row["reason"] = first(str(b.resumeView, "untrusted_reason"), "no_report")
				}
			}
			rows = append(rows, row)
		}
	}
	return M{"enabled": enabled, "records": rows}
}
