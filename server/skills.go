package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
)

var sharedAgents = []string{"codex", "opencode", "pi", "agy"}
var agentIDs = append([]string{"claude"}, sharedAgents...)
var agentEvents = []string{"SessionStart", "UserPromptSubmit"}

// Only an exact match to a shipped guide is eligible for updates.
func originalSkillGuide(names bool) string {
	directions := "Preserve the existing session name."
	if names {
		directions = "When a task begins in an unnamed session, give it a short descriptive label with saurus session rename NAME. Keep user-chosen names."
	}
	return `---
name: saurus
description: Manage Saurus terminal sessions, split panes and run commands when the user asks.
---

Use saurus whoami --json for the current server, session, window and block. Confirm the target with saurus ls and saurus block ls -s SESSION --json. The agent's own pane is $SAURUS_BLOCK. Do not send input to it.

Read only relevant output with saurus capture -b BLOCK --trim. To create a pane use saurus split -b BLOCK --split right. To run a command with its exit status use saurus run -s SESSION --wait --shell=none -- COMMAND. Check saurus help for additional commands. Keep unrelated work running.

` + directions + "\n"
}
func skillGuide(names bool) string {
	return originalSkillGuide(names) + `
## Targeting the right terminal

- "Here" means the pane running this agent. Resolve it again with saurus whoami --json after a move or resume. The pane ID is block_id, its tab is window_id and its workspace is session_id.
- If the user means the pane they are viewing, check saurus client ls --json and saurus client inspect CLIENT --json. A different tab or session can be active. Confirm ambiguous targets before sending input.
- For a different machine, find its label with saurus hosts ls --json. Use saurus -S HOST ls --json and resolve IDs on that host.

## Working with another pane

- Open a worker next to this pane with saurus split -b "$SAURUS_BLOCK" --split right --label worker --json. Read block_ids from the response. For a new tab use saurus window new worker -s SESSION --json.
- For an existing interactive program, use saurus send -b BLOCK --submit -- TEXT only when the requested action needs input. Use saurus send-key -b BLOCK escape for a key. Recheck the pane before each follow-up.
- To use a configured Lua action, find its name with saurus actions --json and dispatch saurus do -b BLOCK ACTION. Client actions use saurus do -C CLIENT ACTION and require Remote Control on the target Mac. Respect that setting.
- Check the resulting state with saurus block ls -s SESSION --json or a relevant capture. Leave existing sessions and panes intact unless the user requests cleanup.
`
}

func managedNaming(data []byte) bool {
	return string(data) == skillGuide(true) || string(data) == originalSkillGuide(true)
}

// Antigravity uses named top-level groups with direct handlers. Claude
// and Codex instead nest handlers inside per-event matcher groups.
type hookFormat struct {
	section string
	events  []string
	direct  bool
}

func formatForAgent(id string) hookFormat {
	if id == "agy" {
		return hookFormat{"saurus", []string{"SessionStart"}, true}
	}
	return hookFormat{"hooks", agentEvents, false}
}

func (format hookFormat) entry(event string, names bool) M {
	if event == "UserPromptSubmit" {
		names = false
	}
	option := ""
	if format.direct {
		option = " --agent agy"
	}
	cmd := fmt.Sprintf(`if [ -n "$SAURUS_BLOCK" ]; then saurus skill context %s%s --session-naming=%t 2>/dev/null || true; fi`, event, option, names)
	handler := M{"type": "command", "command": cmd}
	if format.direct {
		return handler
	}
	return M{"hooks": []any{handler}}
}
func agentContext(block string, target M, names bool) string {
	text := "You are running in a Saurus terminal. Your shell’s SAURUS_BLOCK identifies your pane. Never send input to your own pane."
	if hookID("block", block) {
		text += "\nSAURUS_BLOCK=" + block
		if str(target, "block_id") == block {
			for _, kind := range []string{"session", "window"} {
				if id := str(target, kind+"_id"); hookID(kind, id) {
					text += "\n" + kind + "_id=" + id
				}
			}
		}
	}
	text += "\nUse saurus whoami --json to recheck your position after a move. A tab is a window and a pane is a block. Use saurus skill show for session, pane and Lua commands."
	if names {
		text += " Give an unnamed session a short task label with saurus session rename NAME. Preserve user-chosen labels."
	}
	return text
}

func skillContext(event string, names bool, agents []string) error {
	if len(agents) > 1 || len(agents) == 1 && !slices.Contains(agentIDs, agents[0]) {
		return fmt.Errorf("unknown hook agent")
	}
	agent := ""
	if len(agents) == 1 {
		agent = agents[0]
	}
	if !slices.Contains(formatForAgent(agent).events, event) {
		return fmt.Errorf("unknown hook event")
	}
	block := os.Getenv("SAURUS_BLOCK")
	if block == "" {
		return nil
	}
	if agent == "agy" {
		// A resumed Antigravity conversation may now be in another pane.
		// SessionStart does not repeat there. Never freeze the original IDs.
		message := agentContext("", nil, names)
		fmt.Println(string(encoded(M{"injectSteps": []M{{"systemMessage": M{"systemMessage": message}}}})))
		return nil
	}
	var text string
	if event == "SessionStart" {
		id := ""
		if os.Getenv("OSC7577_TOKEN") != "" {
			if info, err := os.Stdin.Stat(); err == nil && info.Mode()&os.ModeCharDevice == 0 {
				id = hookConversation(os.Stdin)
			}
		}
		text = agentContext(block, hookTarget(block, id), names)
	} else {
		text = "Check saurus whoami --json if the current Saurus pane has changed."
		if hookID("block", block) {
			text += " Current SAURUS_BLOCK=" + block
		}
	}
	fmt.Println(string(encoded(M{"hookSpecificOutput": M{"hookEventName": event, "additionalContext": text}})))
	return nil
}

type skillProfile struct {
	base, scope string
	agents      []string
	names       *bool
	dry, force  bool
}

func (p skillProfile) locations(id string) (skill, hook, reason string) {
	shared := filepath.Join(p.base, ".agents", "skills", "saurus")
	switch id {
	case "claude":
		root := filepath.Join(p.base, ".claude")
		config := "settings.json"
		if p.scope == "project" {
			config = "settings.local.json"
		} else {
			root = first(os.Getenv("CLAUDE_CONFIG_DIR"), root)
		}
		return filepath.Join(root, "skills", "saurus"), filepath.Join(root, config), ""
	case "agy":
		if p.scope == "project" {
			return shared, filepath.Join(p.base, ".agents", "hooks.json"), ""
		}
		return shared, filepath.Join(p.base, ".gemini", "config", "hooks.json"), ""
	case "codex":
		if p.scope == "project" {
			return shared, "", "Install Codex hooks in your account instead of a repository."
		}
		return shared, filepath.Join(first(os.Getenv("CODEX_HOME"), filepath.Join(p.base, ".codex")), "hooks.json"), ""
	default:
		return shared, "", "Command hooks are unsupported for this agent."
	}
}
func (p skillProfile) detected(id string) bool {
	dir := map[string]string{"claude": ".claude", "codex": ".codex", "opencode": ".config/opencode", "pi": ".pi/agent", "agy": ".gemini/antigravity-cli"}[id]
	if _, err := exec.LookPath(id); err == nil {
		return true
	}
	// Finder launches lack most of a login shell's PATH.
	if p.scope == "user" {
		for _, bin := range []string{".local/bin", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".claude/local"} {
			if checkedFile(filepath.Join(p.base, bin, id)) {
				return true
			}
		}
	}
	if path, err := os.Stat(filepath.Join(p.base, dir)); err == nil && path.IsDir() {
		return true
	}
	_, hook, _ := p.locations(id)
	if id == "agy" {
		// The shared .gemini/config directory alone does not imply agy.
		_, err := os.Stat(hook)
		return err == nil
	}
	if hook != "" {
		if path, err := os.Stat(filepath.Dir(hook)); err == nil && path.IsDir() {
			return true
		}
	}
	return false
}

func skillState(data []byte) string {
	if data == nil {
		return "missing"
	}
	if string(data) == skillGuide(true) || string(data) == skillGuide(false) {
		return "current"
	}
	if string(data) == originalSkillGuide(true) || string(data) == originalSkillGuide(false) {
		return "outdated"
	}
	return "foreign"
}
func (format hookFormat) config(raw []byte) (M, M, error) {
	config := M{}
	if len(raw) > 0 {
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.UseNumber()
		if e := dec.Decode(&config); e != nil || config == nil || dec.Decode(new(any)) != io.EOF {
			return nil, nil, fmt.Errorf("expected a single settings object")
		}
	}
	hooks, ok := config[format.section].(M)
	if _, exists := config[format.section]; exists && !ok {
		return nil, nil, fmt.Errorf("expected a %s object", format.section)
	}
	if hooks == nil {
		hooks = M{}
	}
	for _, event := range format.events {
		if entries, exists := hooks[event]; exists {
			if _, ok := entries.([]any); !ok {
				return nil, nil, fmt.Errorf("expected a %s hook list", event)
			}
		}
	}
	return config, hooks, nil
}
func (format hookFormat) ours(entry any, event string) (bool, bool) {
	for _, names := range []bool{false, true} {
		if reflect.DeepEqual(entry, format.entry(event, names)) {
			return true, names
		}
	}
	return false, false
}

func (p skillProfile) hooks(id, path, verb string, guideNames bool) ([]M, *settingsEdit, error) {
	format := formatForAgent(id)
	edit, e := inspectSettings(path)
	if e != nil {
		return nil, nil, e
	}
	config, hooks, e := format.config(edit.before)
	if e != nil {
		return nil, nil, fmt.Errorf("%s: %w", path, e)
	}
	rows := []M{}
	changed := false
	for _, event := range format.events {
		state, change := "missing", "absent"
		entries := list(hooks, event)
		keep := []any{}
		names := false
		for _, entry := range entries {
			if match, choice := format.ours(entry, event); match {
				state = "current"
				names = choice
			} else {
				keep = append(keep, entry)
			}
		}
		row := M{"kind": "hook", "path": path, "state": state, "event": event, "session_naming": names}
		switch verb {
		case "setup":
			if p.names != nil {
				names = *p.names
			} else if state == "missing" {
				names = guideNames
			}
			desired := format.entry(event, names)
			if len(keep)+1 == len(entries) && slices.ContainsFunc(entries, func(v any) bool {
				return reflect.DeepEqual(v, desired)
			}) {
				change = "unchanged"
			} else {
				change = "created"
				if state == "current" {
					change = "updated"
				}
				hooks[event] = append(keep, desired)
				changed = true
			}
		case "remove":
			if state == "current" {
				change = "removed"
				changed = true
				if len(keep) > 0 {
					hooks[event] = keep
				} else {
					delete(hooks, event)
				}
			}
		}
		row["change"] = change
		rows = append(rows, row)
	}
	if !changed {
		return rows, nil, nil
	}
	if len(hooks) == 0 {
		delete(config, format.section)
	} else {
		config[format.section] = hooks
	}
	// Preserve an empty settings file rather than deleting a user's profile.
	out, e := json.MarshalIndent(config, "", "  ")
	if e != nil {
		return nil, nil, e
	}
	edit.after = append(out, '\n')
	return rows, &edit, nil
}

func (p skillProfile) plan(verb string) (M, []settingsEdit, error) {
	groups := map[string][]string{}
	paths := []string{}
	edits := []settingsEdit{}
	reports, steps := []M{}, []M{}
	agents := p.agents
	if len(agents) == 0 {
		for _, id := range agentIDs {
			if verb != "setup" || p.detected(id) {
				agents = append(agents, id)
			}
		}
	}
	if verb == "setup" && len(agents) == 0 {
		// No supported program detected. Install only the shared guide.
		dir, _, _ := p.locations("pi")
		paths = append(paths, dir)
		groups[dir] = sharedAgents
	}
	for _, id := range agents {
		if !slices.Contains(agentIDs, id) {
			return nil, nil, fmt.Errorf("unknown agent %q", id)
		}
		dir, hook, reason := p.locations(id)
		if groups[dir] == nil {
			paths = append(paths, dir)
		}
		groups[dir] = append(groups[dir], id)
		skill, err := inspectSettings(filepath.Join(dir, "SKILL.md"))
		if err != nil {
			return nil, nil, err
		}
		items := []M{{"kind": "skill", "path": dir, "state": skillState(skill.before), "session_naming": managedNaming(skill.before)}}
		if hook == "" {
			for _, event := range agentEvents {
				items = append(items, M{"kind": "hook", "event": event, "state": "unsupported", "change": "skipped", "reason": reason})
			}
		} else {
			rows, edit, err := p.hooks(id, hook, verb, managedNaming(skill.before))
			if err != nil {
				return nil, nil, err
			}
			if edit != nil {
				edits = append(edits, *edit)
			}
			items = append(items, rows...)
		}
		for _, row := range items[1:] {
			row["harnesses"] = []string{id}
			steps = append(steps, row)
		}
		reports = append(reports, M{"id": id, "detected": p.detected(id), "items": items})
	}
	if verb == "status" {
		return M{"scope": p.scope, "harnesses": reports}, nil, nil
	}
	skills := []M{}
	action := "remove"
	if verb == "setup" {
		action = "install"
	}
	for _, dir := range paths {
		if st, e := os.Lstat(dir); e == nil && (!st.IsDir() || st.Mode()&os.ModeSymlink != 0) {
			return nil, nil, fmt.Errorf("refusing to modify %s", dir)
		}
		edit, e := inspectSettings(filepath.Join(dir, "SKILL.md"))
		if e != nil {
			return nil, nil, e
		}
		state := skillState(edit.before)
		change := "absent"
		if verb == "setup" {
			if state == "foreign" && !p.force {
				return nil, nil, fmt.Errorf("user-managed skill at %s", dir)
			}
			names := managedNaming(edit.before)
			if p.names != nil {
				names = *p.names
			}
			edit.after = []byte(skillGuide(names))
			change = "unchanged"
			if !bytes.Equal(edit.before, edit.after) {
				change = "updated"
				if state == "missing" {
					change = "created"
				}
				edits = append(edits, edit)
			}
		} else if state == "current" || state == "outdated" {
			change = "removed"
			edits = append(edits, edit)
		} else if state == "foreign" {
			change = "skipped"
		}
		skills = append(skills, M{"harnesses": groups[dir], "kind": "skill", "path": dir, "change": change})
	}
	return M{"dry_run": p.dry, "action": action, "scope": p.scope, "steps": append(skills, steps...)}, edits, nil
}

func (p skillProfile) apply(verb string) (M, error) {
	result, edits, e := p.plan(verb)
	if e != nil || p.dry || verb == "status" {
		return result, e
	}
	if e = applySettings(edits); e != nil {
		return nil, e
	}
	return result, nil
}

func skillCommand(args, agents []string, o map[string]string) error {
	if len(args) < 2 {
		return fmt.Errorf("use saurus skill status, setup, remove or show")
	}
	verb := args[1]
	switch verb {
	case "show":
		fmt.Print(skillGuide(o["--session-naming"] == "true"))
		return nil
	case "context":
		if len(args) != 3 {
			return fmt.Errorf("missing agent event")
		}
		return skillContext(args[2], o["--session-naming"] == "true", agents)
	case "status", "setup", "remove":
	default:
		return fmt.Errorf("unknown skill command %q", verb)
	}
	if len(args) != 2 {
		return fmt.Errorf("unexpected skill arguments")
	}
	for k := range o {
		if !slices.Contains([]string{"--agent", "--project", "--force", "--session-naming", "--dry-run", "--json"}, k) {
			return fmt.Errorf("unsupported skill option %s", k)
		}
	}
	p := skillProfile{base: home(), scope: "user", agents: agents, dry: o["--dry-run"] == "true", force: o["--force"] == "true"}
	if o["--project"] == "true" {
		path, e := exec.Command("git", "rev-parse", "--show-toplevel").Output()
		if e != nil {
			return fmt.Errorf("--project requires a Git repository")
		}
		p.base = strings.TrimSpace(string(path))
		if !filepath.IsAbs(p.base) {
			return fmt.Errorf("invalid repository root")
		}
		p.scope = "project"
	}
	if raw, ok := o["--session-naming"]; ok {
		value := raw == "true"
		p.names = &value
	}
	result, e := p.apply(verb)
	if e != nil {
		return e
	}
	if o["--json"] == "true" {
		fmt.Println(string(encoded(result)))
		return nil
	}
	if verb == "status" {
		for _, agent := range result["harnesses"].([]M) {
			fmt.Println(agent["id"])
			for _, item := range agent["items"].([]M) {
				fmt.Printf("  %-19s %-12s %s\n", first(str(item, "event"), str(item, "kind")), item["state"], str(item, "path"))
			}
		}
	} else {
		if p.dry {
			fmt.Println("Preview only. No files changed.")
		}
		for _, step := range result["steps"].([]M) {
			fmt.Printf("%-12s %-19s %s\n", step["change"], first(str(step, "event"), str(step, "kind")), first(str(step, "path"), str(step, "reason")))
		}
	}
	return nil
}
