package main

import (
	"fmt"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	lua "github.com/yuin/gopher-lua"
)

type resumeEdit struct {
	source  string
	value   any
	members []M
}

// The same ordered settings feed config check, live records and restore.
// Keep origins outside the rule so a later whole-rule assignment clears
// earlier member overrides, including removals.
type resumeBook struct {
	edits                              map[string]*resumeEdit
	settings, removed, active, omitted []M
	detect                             bool
}

func (r *Runtime) loadFile(file string) error {
	r.loading = true
	defer func() { r.loading = false }()
	return r.L.DoFile(file)
}

func (r *Runtime) setResume(L *lua.LState) int {
	if !r.loading {
		L.RaiseError("rex.set can only be called while loading the configuration")
		return 0
	}
	key, at := L.CheckString(1), L.CheckString(3)
	problem := func(severity, message string) int {
		r.diagnostics = append(r.diagnostics, M{"severity": severity, "source": at, "message": message})
		return 0
	}
	input := L.Get(2)
	if input == lua.LNil {
		return problem("error", fmt.Sprintf("rex.set(%q): expected a value, got nil. Set an item to false to remove it", key))
	}
	if key == "resume.defaults" {
		if input.Type() != lua.LTBool {
			return problem("error", fmt.Sprintf("rex.set: %q must be a boolean, got %s", key, input.Type()))
		}
	} else if name, ok := strings.CutPrefix(key, "resume.trust."); ok && name != "" && name[0] != '.' {
		if !strings.Contains(name, ".") && input.Type() != lua.LTTable && input != lua.LFalse {
			return problem("error", fmt.Sprintf("rex.set: %q must be a table, or false to remove it, got %s", key, input.Type()))
		}
	} else {
		return problem("warning", fmt.Sprintf("rex.set: this version of Saurus does not know the setting %q, so this line has no effect", key))
	}
	value := fromLua(input, 0)
	if name, ok := strings.CutPrefix(key, "resume.trust."); ok && !strings.Contains(name, ".") && value != false {
		if _, valid := value.(M); !valid {
			return problem("error", fmt.Sprintf("rex.set: %q must be a table, or false to remove it, got list", key))
		}
	}
	r.resume.assign(key, at, value)
	return 0
}

func (book *resumeBook) assign(key, at string, value any) {
	if book.edits == nil {
		book.edits = map[string]*resumeEdit{}
	}
	name, field, _ := strings.Cut(strings.TrimPrefix(key, "resume.trust."), ".")
	root := "resume.trust." + name
	if key == "resume.defaults" {
		root = key
		field = ""
	}
	if field == "" {
		if v, ok := value.(M); ok {
			for _, k := range []string{"flags", "env"} {
				removeFalse(obj(v, k))
			}
		}
		book.edits[root] = &resumeEdit{source: at, value: value}
		return
	}
	edit := book.edits[root]
	if edit == nil || edit.value == false {
		obj := M{}
		source := at
		if edit == nil {
			if base := defaultResumeRule(name); base != nil {
				obj = base
				source = "default"
			}
		}
		edit = &resumeEdit{source: source, value: obj}
		book.edits[root] = edit
	}
	table := edit.value.(M)
	edit.members = slices.DeleteFunc(edit.members, func(m M) bool {
		k := str(m, "key")
		return k == key || strings.HasPrefix(k, key+".")
	})
	member := M{"key": key, "source": at}
	group, sub, nested := strings.Cut(field, ".")
	if nested && (group == "flags" || group == "env") {
		items := obj(table, group)
		table[group] = items
		if value == false {
			delete(items, sub)
			member["removed"] = true
		} else {
			if old, ok := items[sub].(M); ok && group == "flags" {
				if word, ok := value.(string); ok {
					value = word
					if count := old["values"]; count != nil && count != "none" {
						value = M{"1": word, "values": count}
					}
				}
			}
			items[sub] = value
		}
	} else {
		if group == "flags" || group == "env" {
			if m, ok := value.(M); ok {
				removeFalse(m)
			}
		}
		table[field] = value
	}
	edit.members = append(edit.members, member)
}
func removeFalse(items M) {
	for k, v := range items {
		if v == false {
			delete(items, k)
		}
	}
}

func (r *Runtime) finishSettings() {
	b := &r.resume
	b.settings, b.removed, b.active, b.omitted = []M{}, []M{}, []M{}, []M{}
	b.detect = false
	if r.meta == nil {
		r.meta = M{}
	}
	chosen := M{}
	r.meta["settings"] = chosen
	names := map[string]bool{}
	for _, name := range builtinPrograms {
		names[name] = true
	}
	defaults := true
	offAt := ""
	for _, key := range slices.Sorted(maps.Keys(b.edits)) {
		edit := b.edits[key]
		if key == "resume.defaults" {
			defaults, _ = edit.value.(bool)
			offAt = edit.source
		} else {
			name := strings.TrimPrefix(key, "resume.trust.")
			if edit.value == false {
				if names[name] {
					b.removed = append(b.removed, M{"key": key, "source": edit.source})
					chosen[key] = false
				}
				continue
			}
			names[name] = true
		}
		chosen[key] = edit.value
		row := M{"key": key, "value": edit.value, "source": edit.source}
		if len(edit.members) > 0 {
			// Inherited defaults keep their removals before new overrides.
			if edit.source == "default" {
				slices.SortStableFunc(edit.members, func(a, b M) int {
					if a["removed"] == b["removed"] {
						return 0
					}
					if a["removed"] == true {
						return -1
					}
					return 1
				})
			}
			row["members"] = edit.members
		}
		b.settings = append(b.settings, row)
	}
	for _, name := range slices.Sorted(maps.Keys(names)) {
		key := "resume.trust." + name
		at := "default"
		var rule M
		var changes []M
		if edit := b.edits[key]; edit != nil {
			at = edit.source
			rule, _ = edit.value.(M)
			changes = edit.members
		} else {
			rule = defaultResumeRule(name)
		}
		omit := func(reason, source string) {
			b.omitted = append(b.omitted, M{"name": name, "reason": reason, "source": source})
		}
		warn := func(source, message string) {
			r.diagnostics = append(r.diagnostics, M{"severity": "warning", "source": source, "message": "setting: " + message})
		}
		if rule == nil {
			omit("removed", at)
			continue
		}
		if at == "default" && !defaults {
			omit("defaults_off", offAt)
			for _, row := range changes {
				warn(str(row, "source"), str(row, "key")+" changes a disabled built-in rule. Set the whole rule to keep it")
			}
			continue
		}
		active := maps.Clone(rule)
		for _, field := range []string{"detect", "dir", "except", "run"} {
			if active[field] == false {
				delete(active, field)
			}
		}
		if err := validateResume(active); err != nil {
			omit("mistake", at)
			origin := at
			if len(changes) > 0 {
				origin = str(changes[len(changes)-1], "source")
			}
			warn(origin, key+": "+err.Error()+", so this rule is ignored")
			continue
		}
		if word, ok := active["except"].(string); ok {
			active["except"] = []any{word}
		}
		if flags, ok := active["flags"].(M); ok {
			effective := M{}
			for k, v := range flags {
				mode, amount := resumeFlag(v)
				if mode == "refuse" {
					continue
				}
				if amount == "none" {
					effective[k] = mode
				} else {
					effective[k] = M{"1": mode, "values": obj(flags, k)["values"]}
				}
			}
			active["flags"] = effective
		}
		if flag(active, "detect", false) {
			b.detect = true
		}
		if active["run"] != nil {
			for i, v := range list(active, "command") {
				if spec, ok := v.(M); ok && str(spec, "match") == "any" {
					warn(at, fmt.Sprintf("%s: command element %d matches any argument, but run always starts the same command", key, i+1))
				}
			}
		}
		entry := M{"name": name, "source": at, "rule": active}
		if at == "default" {
			entry["built_in"] = true
		}
		if len(changes) > 0 {
			entry["changes"] = changes
		}
		var kept []string
		for k, v := range obj(active, "env") {
			if v == "keep" {
				kept = append(kept, k)
			}
		}
		if len(kept) > 0 {
			slices.Sort(kept)
			entry["kept_env"] = kept
		}
		b.active = append(b.active, entry)
	}
}

func resumeWords(value any) []string {
	if word, ok := value.(string); ok {
		return []string{word}
	}
	items, _ := value.([]any)
	var words []string
	for _, item := range items {
		v, ok := item.(string)
		if !ok {
			return nil
		}
		words = append(words, v)
	}
	return words
}
func validResumeText(s string) bool {
	return s != "" && utf8.ValidString(s) && strings.IndexFunc(s, unicode.IsControl) < 0
}
func resumeDir(dir string) bool {
	return validResumeText(dir) && (filepath.IsAbs(dir) || dir == "~" || strings.HasPrefix(dir, "~/"))
}
func executableName(name string) bool {
	return validResumeText(name) && name != "." && name != ".." && !strings.HasPrefix(name, "-") && (!strings.Contains(name, "/") || filepath.IsAbs(name) && filepath.Base(name) != "/")
}

func resumeFlag(v any) (string, string) {
	if s, ok := v.(string); ok {
		return s, "none"
	}
	m, ok := v.(M)
	if !ok {
		return "", ""
	}
	for key := range m {
		if key != "1" && key != "action" && key != "values" {
			return "", ""
		}
	}
	if m["1"] != nil && m["action"] != nil {
		return "", ""
	}
	word := first(str(m, "1"), str(m, "action"))
	switch m["values"] {
	case nil, "none":
		return word, "none"
	case 1.0:
		return word, "one"
	case "optional", "many":
		return word, str(m, "values")
	}
	return "", ""
}

var resumeEnvKey = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func validateResume(rule M) error {
	for _, key := range slices.Sorted(maps.Keys(rule)) {
		switch key {
		case "command", "dir", "detect", "except", "flags", "run", "env":
		default:
			return fmt.Errorf("unknown member %q", key)
		}
	}
	if _, ok := rule["detect"].(bool); rule["detect"] != nil && !ok {
		return fmt.Errorf("detect must be a boolean")
	}
	detect := flag(rule, "detect", false)
	words := list(rule, "command")
	if len(words) == 0 {
		return fmt.Errorf("command is missing")
	}
	for i, token := range words {
		if m, ok := token.(M); ok && i > 0 {
			if len(m) > 2 {
				return fmt.Errorf("unknown matcher option at position %d", i+1)
			}
			switch str(m, "match") {
			case "id", "uuid", "name":
				if len(m) == 2 && !validResumeText(str(m, "prefix")) {
					return fmt.Errorf("invalid prefix at position %d", i+1)
				}
			case "under":
				if !resumeDir(str(m, "dir")) {
					return fmt.Errorf("expected an absolute directory for rex.match.under")
				}
			case "any":
				if len(m) != 1 || !detect {
					return fmt.Errorf("command element %d: rex.match.any needs detect = true", i+1)
				}
			default:
				return fmt.Errorf("unrecognized matcher at position %d", i+1)
			}
			continue
		}
		options := resumeWords(token)
		if len(options) == 0 {
			return fmt.Errorf("invalid command element %d", i+1)
		}
		for _, literal := range options {
			if !validResumeText(literal) || i == 0 && !executableName(literal) {
				return fmt.Errorf("invalid command element %d", i+1)
			}
		}
	}
	if rule["run"] != nil {
		if !detect {
			return fmt.Errorf("run needs detect = true")
		}
		argv := resumeWords(list(rule, "run"))
		if len(argv) == 0 || !executableName(argv[0]) {
			return fmt.Errorf("run needs a fixed program")
		}
		for _, word := range argv[1:] {
			if !validResumeText(word) {
				return fmt.Errorf("invalid run argument")
			}
		}
	}
	if rule["dir"] != nil {
		dirs := resumeWords(rule["dir"])
		if len(dirs) == 0 {
			return fmt.Errorf("expected at least one directory")
		}
		for _, dir := range dirs {
			if !resumeDir(dir) {
				return fmt.Errorf("dir: %q must be absolute or start with ~", dir)
			}
		}
	}
	if rule["except"] != nil {
		if rule["flags"] == nil {
			return fmt.Errorf("except needs flags")
		}
		exclusions := resumeWords(rule["except"])
		if len(exclusions) == 0 {
			return fmt.Errorf("except needs one or more subcommands")
		}
		for _, word := range exclusions {
			if !validResumeText(word) || strings.HasPrefix(word, "-") || strings.IndexFunc(word, unicode.IsSpace) >= 0 {
				return fmt.Errorf("invalid excluded word %q", word)
			}
		}
	}
	for _, group := range []string{"env", "flags"} {
		if rule[group] == nil {
			continue
		}
		entries, ok := rule[group].(M)
		if !ok {
			return fmt.Errorf("%s: expected a table", group)
		}
		for _, k := range slices.Sorted(maps.Keys(entries)) {
			if group == "env" {
				if !resumeEnvKey.MatchString(k) || entries[k] != "keep" && entries[k] != "drop" {
					return fmt.Errorf("env: %q needs keep or drop", k)
				}
			} else {
				action, values := resumeFlag(entries[k])
				if len(k) < 2 || k == "--" || k[0] != '-' || strings.ContainsAny(k, "= \t\r\n") || !validResumeText(k) || values == "" || action != "keep" && action != "drop" && action != "refuse" {
					return fmt.Errorf("invalid flag %q", k)
				}
			}
		}
	}
	return nil
}
