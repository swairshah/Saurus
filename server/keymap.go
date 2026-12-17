package main

import (
	"crypto/sha256"
	"fmt"
	"maps"
	"os"
	"regexp"
	"slices"
	"strings"
)

func (r *Runtime) readKeys() error {
	v, err := r.invoke("_keys")
	r.keys, _ = v.(M)
	r.argChecks = r.bindingValidators()
	r.keyPaths = make(map[string]bool)
	// Lua has already marked removed definitions as skipped. Remaining
	// unbind operations apply to lower layers (such as client defaults),
	// never to the surviving functions in the same file.
	var lower, bindings []any
	forward := map[string]M{}
	for _, step := range asMaps(r.keys, "steps") {
		switch str(step, "op") {
		case "mode", "remove":
			lower = append(lower, step)
			continue
		case "bind":
			if flag(step, "handler", false) {
				// Multiple callbacks run in reverse registration order, but
				// advertise a single forwarding row at the last callback.
				key := str(step, "key")
				if old := forward[key]; old != nil {
					old["op"] = "skip"
				}
				delete(step, "args")
				forward[key] = step
				r.keyPaths[key] = true
			}
		}
		bindings = append(bindings, step)
	}
	type identity struct{ mode, key, action, args string }
	visible := map[identity]M{}
	for _, raw := range bindings {
		step := raw.(M)
		if str(step, "op") != "bind" {
			continue
		}
		id := identity{str(step, "mode"), str(step, "key"), str(step, "action"), string(encoded(step["args"]))}
		if old := visible[id]; old != nil {
			step["op"] = "duplicate"
			step["previous"] = old["source"]
			if flag(step, "handler", false) {
				old["handler"] = true
			}
		} else {
			visible[id] = step
		}
	}
	if len(lower) > 0 {
		r.keys["steps"] = append(lower, bindings...)
	}
	if r.meta != nil {
		r.meta["key_steps"] = r.keys["steps"]
	}
	return err
}
func (r *Runtime) versionKeys(d *Server, old *Runtime) {
	data, err := os.ReadFile(configPath())
	hash := sha256.New()
	hash.Write(data)
	hash.Write(encoded(r.keys))
	hash.Write(encoded(r.meta))
	r.configVersion = M{"path": configPath(), "exists": err == nil, "instance_id": d.instance, "generation": num(old.configVersion, "generation", 0) + 1, "hash": fmt.Sprintf("%x", hash.Sum(nil))}
	r.meta["key_revision"] = r.configVersion["hash"]
}

var modeName = regexp.MustCompile(`^[a-z0-9_-]+$`)

func canonicalKey(key string) string {
	if normalized, err := parseChord(key); err == nil {
		return normalized
	}
	// Public clients may advertise additional, client-specific keys.
	return key
}

type shortcut struct {
	mode, action, source string
	keys                 []string
	args                 any
	hasArgs              bool
	builtin              bool
}

func (b shortcut) row() M {
	v := M{"keys": b.keys, "action": b.action, "source": b.source}
	if b.mode != "" {
		v["mode"] = b.mode
	}
	if b.args != nil || b.hasArgs {
		v["args"] = b.args
	}
	return v
}

func (b shortcut) path() string {
	key := strings.Join(b.keys, " ")
	if b.mode != "" {
		return b.mode + "/" + key
	}
	return key
}

type keyMode struct {
	exclusive bool
	blocked   [][]string
	source    string
}
type shortcutCheck struct {
	slot      int
	binding   shortcut
	validator *actionValidator
}
type shortcutTable struct {
	entries    []shortcut
	modes      map[string]*keyMode
	order      []string
	warnings   []M
	known      map[string]bool
	checks     []shortcutCheck
	validators map[string]*actionValidator
	validate   bool
}

func (b shortcut) warning(message string) M {
	w := M{"severity": "warning", "source": b.source, "message": message}
	if len(b.keys) > 0 {
		w["key"] = strings.Join(b.keys, " ")
	}
	if b.action != "" {
		w["action"] = b.action
	}
	if b.mode != "" {
		w["mode"] = b.mode
	}
	return w
}
func (t *shortcutTable) warn(b shortcut, message string) {
	if !b.builtin {
		t.warnings = append(t.warnings, b.warning(message))
	}
}

// Check every declaration in source order, even when a later layer
// removes it. Reserve the position for a schema error, but validate after
// releasing the server lock so a slow schema can't stall terminal input.
func (t *shortcutTable) check(b shortcut) {
	if b.builtin || !t.validate {
		return
	}
	if !t.known[b.action] {
		t.warn(b, fmt.Sprintf("unknown action %q", b.action))
		return
	}
	validator := t.validators[b.action]
	if validator == nil {
		validator = blockArgChecks[b.action]
	}
	if validator != nil {
		t.checks = append(t.checks, shortcutCheck{len(t.warnings), b, validator})
		t.warnings = append(t.warnings, nil)
	}
}

func (t *shortcutTable) mode(name string) *keyMode {
	if t.modes[name] == nil {
		t.modes[name] = &keyMode{}
		t.order = append(t.order, name)
	}
	return t.modes[name]
}
func (t *shortcutTable) duplicate(b shortcut, previous string) {
	t.warn(b, fmt.Sprintf("%q is already bound to %q at %s, so the duplicate at %s is ignored",
		b.path(), b.action, previous, b.source))
}

func (t *shortcutTable) apply(op string, b shortcut, seen map[string]bool) error {
	if b.mode != "" && (!modeName.MatchString(b.mode) || b.mode == "root") {
		return badRequest("invalid mode name")
	}
	if op == "remove" && len(b.keys) == 0 && b.mode != "" {
		if b.action != "" {
			return badRequest("cannot remove a mode by action")
		}
		delete(t.modes, b.mode)
		t.order = remove(t.order, b.mode)
		t.entries = slices.DeleteFunc(t.entries, func(e shortcut) bool { return e.mode == b.mode })
		return nil
	}
	if len(b.keys) == 0 {
		return badRequest("missing keys")
	}
	for i, k := range b.keys {
		if k == "" {
			return badRequest("expected nonempty keys")
		}
		b.keys[i] = canonicalKey(k)
	}
	if op == "remove" {
		before := len(t.entries)
		t.entries = slices.DeleteFunc(t.entries, func(e shortcut) bool {
			return e.mode == b.mode && slices.Equal(e.keys, b.keys) && (b.action == "" || b.action == e.action)
		})
		if b.mode != "" && b.action == "" {
			m := t.mode(b.mode)
			if !slices.ContainsFunc(m.blocked, func(k []string) bool { return slices.Equal(k, b.keys) }) {
				m.blocked = append(m.blocked, b.keys)
			}
		} else if len(t.entries) == before {
			if b.action != "" {
				t.warn(b, fmt.Sprintf("%q is not bound to %q", b.action, b.path()))
			} else {
				t.warn(b, fmt.Sprintf("nothing is bound to %q", b.path()))
			}
		}
		return nil
	}
	if b.action == "" {
		return badRequest("binding requires action")
	}
	t.check(b)
	if seen != nil {
		// Canonicalize before comparison. An identical action in another
		// layer or with different arguments is a separate binding.
		id := string(encoded([]any{b.mode, b.keys, b.action, b.hasArgs, b.args}))
		if seen[id] {
			t.duplicate(b, b.source)
			return nil
		}
		seen[id] = true
	}
	if b.mode != "" {
		t.mode(b.mode)
	}
	t.entries = append(t.entries, b)
	return nil
}
func (t *shortcutTable) script(r *Runtime) error {
	if r == nil {
		return nil
	}
	for _, entry := range asMaps(r.keys, "steps") {
		op := str(entry, "op")
		b := shortcut{action: str(entry, "action"), mode: str(entry, "mode"), source: str(entry, "source"), args: entry["args"]}
		switch op {
		case "mode":
			m := t.mode(b.mode)
			m.exclusive = flag(entry, "exclusive", false)
			m.source = b.source
		case "bind", "remove", "duplicate":
			if k := str(entry, "key"); k != "" {
				for _, part := range list(entry, "keys") {
					if key, ok := part.(string); ok {
						b.keys = append(b.keys, key)
					}
				}
				if len(b.keys) == 0 {
					b.keys = strings.Split(k, ">")
				}
			}
			if op == "duplicate" {
				t.check(b)
				t.duplicate(b, str(entry, "previous"))
				continue
			}
			if e := t.apply(op, b, nil); e != nil {
				return e
			}
		}
	}
	return nil
}
func (t *shortcutTable) layers(rows []M, names map[string]bool, builtin bool) error {
	for _, layer := range rows {
		name := str(layer, "name")
		if name == "" || names[name] || strings.Contains(name, ":") {
			return badRequest("expected a unique layer name without a colon")
		}
		names[name] = true
		seen := map[string]bool{}
		for _, field := range []string{"removals", "bindings"} {
			op := "bind"
			if field == "removals" {
				op = "remove"
			}
			for _, entry := range asMaps(layer, field) {
				b := shortcut{mode: str(entry, "mode"), action: str(entry, "action"), source: name, builtin: builtin}
				b.args, b.hasArgs = entry["args"]
				for _, key := range list(entry, "keys") {
					value, _ := key.(string)
					b.keys = append(b.keys, value)
				}
				if err := t.apply(op, b, seen); err != nil {
					return err
				}
			}
		}
	}
	return nil
}
func (t *shortcutTable) finish(result M) {
	for _, check := range t.checks {
		b := check.binding
		if err := check.validator.validate(b.args); err != nil {
			t.warnings[check.slot] = b.warning(fmt.Sprintf("arguments for %q: %v", b.action, err))
		}
	}
	t.warnings = slices.DeleteFunc(t.warnings, func(w M) bool { return w == nil })
	modes := []M{}
	used := map[string]bool{}
	bindings := []M{}
	for _, b := range t.entries {
		used[b.mode] = true
		bindings = append(bindings, b.row())
	}
	// Report empty modes in declaration order, before sorting the output
	// by name. A blocked fallback key isn't an executable binding.
	for _, name := range t.order {
		m := t.modes[name]
		if !used[name] && m.source != "" {
			t.warn(shortcut{source: m.source, mode: name}, fmt.Sprintf("mode %q is declared but nothing is bound in it", name))
		}
	}
	for _, b := range t.entries {
		if b.action == "client.mode.enter" {
			a, _ := b.args.(M)
			if name, ok := a["name"].(string); ok && t.modes[name] == nil {
				t.warn(b, fmt.Sprintf("mode %q is not defined", name))
			}
		}
	}
	first := map[string]shortcut{}
	warned := map[string]bool{}
	for _, b := range slices.Backward(t.entries) {
		k := b.mode + "/" + b.keys[0]
		if top, ok := first[k]; !ok {
			first[k] = b
		} else if (len(b.keys) > 1) != (len(top.keys) > 1) && !warned[k] {
			b.builtin = b.builtin && top.builtin
			if len(b.keys) == 1 {
				t.warn(b, fmt.Sprintf("%q (%s) cannot fire, because key sequence %q is bound above it (%s)",
					b.path(), b.source, top.path(), top.source))
			} else {
				t.warn(b, fmt.Sprintf("key sequence %q (%s) cannot start, because %q is bound to %q above it (%s)",
					b.path(), b.source, top.path(), top.action, top.source))
			}
			warned[k] = true
		}
	}
	slices.Sort(t.order)
	for _, name := range t.order {
		m := t.modes[name]
		row := M{"name": name, "exclusive": m.exclusive}
		if len(m.blocked) > 0 {
			row["blocked"] = m.blocked
		}
		modes = append(modes, row)
	}
	slices.Reverse(bindings)
	result["bindings"] = bindings
	result["diagnostics"] = t.warnings
	if len(modes) > 0 {
		result["modes"] = modes
	}
}

var blockActions = func() []M {
	rows := []M{}
	for _, creator := range apiHelp["block_types"].([]M) {
		for _, method := range creator["methods"].([]M) {
			name := str(creator, "creator") + "." + str(method, "name")
			action := M{"name": name, "kind": "block", "args": method["args_schema"], "description": blockDescriptions[name]}
			if name == terminal+".clear" || name == terminal+".reset" {
				delete(action, "args")
				action["category"] = "Pane"
				if name == terminal+".clear" {
					action["title"] = "Clear Terminal"
					action["keywords"] = "terminal clear screen scrollback erase cmd+k ctrl+l"
				} else {
					action["title"] = "Reset Terminal"
					action["keywords"] = "terminal reset clear scrollback emulator can ris"
				}
			}
			rows = append(rows, action)
		}
	}
	slices.SortFunc(rows, func(a, b M) int { return strings.Compare(str(a, "name"), str(b, "name")) })
	return rows
}()

// The desktop only needs search metadata for commands that can run
// directly from the palette. Keep full schemas out of state updates.
func paletteActions(actions []M) M {
	items := M{}
	for _, a := range actions {
		if str(a, "kind") == "block" && str(a, "title") != "" && a["args"] == nil {
			items[str(a, "name")] = fields(a, "title category keywords description")
		}
	}
	return items
}

var localPaletteActions = paletteActions(blockActions)

var blockArgChecks = func() map[string]*actionValidator {
	checks := map[string]*actionValidator{}
	for _, a := range blockActions {
		checks[str(a, "name")] = newActionValidator(a["args"])
	}
	return checks
}()

func (d *Server) keymap(peer *Peer, p M) (M, error) {
	if id := str(p, "client_id"); id != "" && id != peer.ID {
		return nil, badRequest("expected this client's ID")
	}
	if _, legacy := p["bindings"]; legacy {
		return nil, badRequest("send bindings in defaults")
	}
	offered := asMaps(p, "actions")
	table := shortcutTable{
		modes: map[string]*keyMode{}, warnings: append([]M{}, d.config.diagnostics...),
		known:    map[string]bool{"client.key.forward": true},
		validate: len(offered) != 0, validators: d.config.argChecks,
	}
	for _, a := range offered {
		if str(a, "name") == "" {
			return nil, badRequest("action name is required")
		}
		table.known[str(a, "name")] = true
	}
	actions := []M{}
	for _, entry := range asMaps(d.config.keys, "actions") {
		name := str(entry, "name")
		spec := maps.Clone(obj(obj(d.config.meta, "actions"), name))
		spec["name"] = name
		spec["kind"] = "lua"
		spec["source"] = entry["source"]
		actions = append(actions, spec)
		table.known[name] = true
	}
	for _, a := range blockActions {
		table.known[str(a, "name")] = true
	}
	result := M{"config": d.config.configVersion}
	switch str(p, "server_actions") {
	case "none":
	case "configured":
		if len(actions) > 0 {
			result["actions"] = actions
		}
	default:
		result["actions"] = append(actions, blockActions...)
	}
	names := map[string]bool{}
	if e := table.layers(asMaps(p, "defaults"), names, true); e != nil {
		return nil, e
	}
	if e := table.script(d.config); e != nil {
		return nil, e
	}
	if e := table.script(peer.script); e != nil {
		return nil, e
	}
	if e := table.layers(asMaps(p, "overrides"), names, false); e != nil {
		return nil, e
	}
	if _, ok := p["actions"]; ok {
		peer.offerActions(offered)
	}
	// The table now owns a snapshot of this request. Do schema work
	// without holding up terminal input or a subsequent keymap request.
	d.Unlock()
	defer d.Lock()
	table.finish(result)
	return result, nil
}
