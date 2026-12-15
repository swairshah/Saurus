package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

func beneath(root, path string, allowRoot bool) bool {
	if !filepath.IsAbs(root) || !filepath.IsAbs(path) {
		return false
	}
	rel, e := filepath.Rel(root, path)
	return e == nil && (allowRoot || rel != ".") && rel != ".." && !strings.HasPrefix(rel, "../")
}

func resumeLocation(root, path string, allowRoot bool) bool {
	root = expand(root)
	if !beneath(root, path, allowRoot) {
		return false
	}
	actual, err := filepath.EvalSymlinks(path)
	if err != nil {
		return false
	}
	base, err := filepath.EvalSymlinks(root)
	return err == nil && beneath(base, actual, allowRoot)
}

func matchResumeWord(spec any, word, cwd string, detect bool) bool {
	if !validResumeText(word) {
		return false
	}
	pattern, ok := spec.(M)
	if !ok {
		return slices.Contains(resumeWords(spec), word)
	}
	kind := str(pattern, "match")
	switch kind {
	case "any":
		return detect && word[0] != '-'
	case "under":
		if slices.Contains(strings.Split(word, "/"), "..") {
			return false
		}
		if detect && !filepath.IsAbs(word) && !strings.HasPrefix(word, "-") {
			word = filepath.Join(cwd, word)
		}
		return resumeLocation(str(pattern, "dir"), word, false)
	}
	tail, ok := strings.CutPrefix(word, str(pattern, "prefix"))
	matcher := identifiers[kind]
	return ok && matcher != nil && matcher.MatchString(tail) && !strings.Contains(tail, "/.")
}

func ruleDirectory(rule M, dir string) bool {
	if rule["dir"] == nil {
		return true
	}
	for _, root := range resumeWords(rule["dir"]) {
		if resumeLocation(root, dir, true) {
			return true
		}
	}
	return false
}

func resumeArgvOK(args []string) bool {
	if len(args) == 0 || len(args) > 512 || !executableName(args[0]) {
		return false
	}
	total := 0
	for _, arg := range args {
		total += len(arg) + 1
		if total > 128<<10 || !utf8.ValidString(arg) || strings.IndexFunc(arg, unicode.IsControl) >= 0 {
			return false
		}
	}
	return true
}

// No parsing of a shell command line. Consume only the words belonging to a
// declared flag, including a mandatory value that starts with a dash.
func consumeResumeFlag(flags M, words []string) (int, bool) {
	key := words[0]
	assigned := false
	if strings.HasPrefix(key, "--") {
		key, _, assigned = strings.Cut(key, "=")
	}
	action, arity := resumeFlag(flags[key])
	if action != "keep" && action != "drop" {
		return 0, false
	}
	count := 1
	switch arity {
	case "none":
		if assigned {
			return 0, false
		}
	case "one":
		if !assigned {
			if len(words) < 2 {
				return 0, false
			}
			count++
		}
	case "optional", "many":
		if !assigned || arity == "many" {
			for count < len(words) && !strings.HasPrefix(words[count], "-") {
				count++
				if arity == "optional" {
					break
				}
			}
		}
	default:
		return 0, false
	}
	return count, action == "keep"
}

// Actual arguments supply optional flags. A program report may supply the
// required session identifier, but it cannot grant itself new launch flags.
func reportCommand(rule M, report, started []string, cwd string) ([]string, string) {
	command := list(rule, "command")
	if len(report) < len(command) || len(command) == 0 {
		return nil, "command_mismatch"
	}
	for i, spec := range command[1:] {
		if !matchResumeWord(spec, report[i+1], cwd, false) {
			return nil, "command_mismatch"
		}
	}
	result := slices.Clone(report[:len(command)])
	if rule["flags"] == nil {
		if len(report) != len(command) {
			return nil, "command_mismatch"
		}
		return result, ""
	}
	flags := obj(rule, "flags")
	// A reported suffix is valid only if it consists entirely of declared flags.
	for rest := report[len(command):]; len(rest) > 0; {
		n, _ := consumeResumeFlag(flags, rest)
		if n == 0 {
			return nil, "flag_not_listed"
		}
		rest = rest[n:]
	}
	if len(started) == 0 {
		return nil, "missing_argv"
	}
	words := started[1:]
	if len(words) >= len(command)-1 {
		skip := true
		for i, spec := range command[1:] {
			if !matchResumeWord(spec, words[i], cwd, false) {
				skip = false
				break
			}
		}
		if skip {
			words = words[len(command)-1:]
		}
	}
	firstPlain := true
	for len(words) > 0 {
		if words[0] == "--" {
			break
		}
		if !strings.HasPrefix(words[0], "-") {
			if firstPlain && slices.Contains(resumeWords(rule["except"]), words[0]) {
				return nil, "excluded_subcommand"
			}
			firstPlain = false
			words = words[1:]
			continue
		}
		n, keep := consumeResumeFlag(flags, words)
		if n == 0 {
			return nil, "flag_not_listed"
		}
		if keep {
			result = append(result, words[:n]...)
		}
		words = words[n:]
	}
	return result, ""
}

// For detection every positional argument must match. In particular, a rule
// for a single destination must never capture an additional remote command.
func detectCommand(rule M, program string, started []string, cwd string) ([]string, string) {
	if !flag(rule, "detect", false) || len(started) == 0 {
		return nil, "missing_report"
	}
	command := list(rule, "command")
	result := []string{program}
	pos := 1
	words := started[1:]
	for len(words) > 0 && words[len(words)-1] == "" {
		words = words[:len(words)-1]
	}
	firstPlain := true
	for len(words) > 0 {
		word := words[0]
		if pos < len(command) && matchResumeWord(command[pos], word, cwd, true) {
			if !strings.HasPrefix(word, "-") {
				if firstPlain && slices.Contains(resumeWords(rule["except"]), word) {
					return nil, "excluded_subcommand"
				}
				firstPlain = false
			}
			pos++
			result = append(result, word)
			words = words[1:]
			continue
		}
		if !strings.HasPrefix(word, "-") {
			return nil, "command_mismatch"
		}
		n, keep := consumeResumeFlag(obj(rule, "flags"), words)
		if n == 0 {
			return nil, "flag_not_listed"
		}
		if keep {
			result = append(result, words[:n]...)
		}
		words = words[n:]
	}
	if pos != len(command) {
		return nil, "command_mismatch"
	}
	if fixed := resumeWords(rule["run"]); len(fixed) > 0 {
		return fixed, ""
	}
	return result, ""
}

func checkedFile(path string) bool {
	if !filepath.IsAbs(path) || !validResumeText(path) {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular() && info.Mode().Perm()&0111 != 0
}
func resolveProgram(name, path string) string {
	if !executableName(name) {
		return ""
	}
	if filepath.IsAbs(name) {
		if checkedFile(name) {
			return name
		}
		return ""
	}
	for _, dir := range filepath.SplitList(path) {
		if !filepath.IsAbs(dir) {
			continue
		}
		candidate := filepath.Join(dir, name)
		if checkedFile(candidate) {
			return candidate
		}
	}
	return ""
}
