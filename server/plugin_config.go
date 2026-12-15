package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

type pluginSpec struct {
	name, program, source string
	args, env             []string
	settings              M
	disabled              bool
}

var pluginName = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]{0,199}$`)

func validPluginName(name string) bool {
	return pluginName.MatchString(name) && !strings.Contains(name, "..") && !strings.HasSuffix(name, ".")
}

func (s pluginSpec) summary() M {
	return M{"name": s.name, "program": s.program, "disabled": s.disabled, "source": s.source}
}

func parsePlugin(p M, dir string) (pluginSpec, error) {
	s := pluginSpec{name: str(p, "name"), source: str(p, "source"), disabled: flag(p, "disabled", false), program: str(p, "program")}
	fail := func(why string) (pluginSpec, error) { return s, fmt.Errorf("rex.plugin requires %s", why) }
	if !validPluginName(s.name) {
		return fail("a valid name")
	}
	if _, ok := p["disabled"].(bool); p["disabled"] != nil && !ok {
		return fail("a boolean disabled option")
	}
	if (s.program == "" && !s.disabled) || strings.ContainsRune(s.program, 0) {
		return fail("a program path")
	}
	if strings.Contains(s.program, "/") {
		s.program = expand(s.program)
		if !filepath.IsAbs(s.program) {
			s.program = filepath.Join(dir, s.program)
		}
	}
	for _, k := range []string{"settings", "env"} {
		if _, ok := p[k].(M); p[k] != nil && !ok {
			return fail("an object for " + k)
		}
	}
	s.settings = obj(p, "settings")
	for _, k := range slices.Sorted(maps.Keys(obj(p, "env"))) {
		v, ok := obj(p, "env")[k].(string)
		if !ok || k == "" || strings.ContainsAny(k, "=\x00") || strings.ContainsRune(v, 0) || strings.HasPrefix(k, "REX_BLOCKSERVER_") {
			return fail("string environment entries with valid names")
		}
		s.env = append(s.env, k+"="+v)
	}
	if p["args"] != nil && list(p, "args") == nil && string(encoded(p["args"])) != "{}" {
		return fail("an array for args")
	}
	for _, v := range list(p, "args") {
		a, ok := v.(string)
		if !ok || strings.ContainsRune(a, 0) {
			return fail("string arguments")
		}
		s.args = append(s.args, a)
	}
	return s, nil
}

// Do not put plugin arguments, environment or settings in the metadata
// forwarded to GUI clients. Config check also uses this path and never spawns.
func (r *Runtime) readPlugins(file string) error {
	value, e := r.invoke("_plugins")
	if e != nil {
		return e
	}
	entries, _ := value.([]any)
	r.plugins = map[string]pluginSpec{}
	for _, item := range entries {
		row, _ := item.(M)
		s, err := parsePlugin(row, filepath.Dir(file))
		if err != nil {
			return fmt.Errorf("%s: %w", s.source, err)
		}
		if _, ok := r.plugins[s.name]; ok {
			return fmt.Errorf("%s: duplicate plugin name %q", s.source, s.name)
		}
		r.plugins[s.name] = s
	}
	return nil
}

func discoverPlugins(dirs []string, configured map[string]pluginSpec) map[string]pluginSpec {
	found := map[string]pluginSpec{}
	seen := map[string]bool{}
	for name, s := range configured {
		if !s.disabled {
			found[name] = s
		}
		seen[s.program] = true
	}
	for _, dir := range dirs {
		entries, _ := os.ReadDir(dir)
		for _, entry := range entries {
			path := filepath.Join(dir, entry.Name())
			info, err := entry.Info()
			if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0111 == 0 || seen[path] {
				continue
			}
			name := entry.Name()
			if _, overridden := configured[name]; overridden {
				continue
			}
			if _, duplicate := found[name]; duplicate {
				name = path
			}
			seen[path] = true
			found[name] = pluginSpec{name: name, program: path, source: "--block-dir"}
		}
	}
	return found
}
