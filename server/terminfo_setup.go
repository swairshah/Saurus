package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
)

func installTermEntry(t termPaths, dry bool) (string, error) {
	dir, e := os.MkdirTemp("", "saurus-tic-")
	if e != nil {
		return "", e
	}
	defer os.RemoveAll(dir)
	tic := exec.Command("tic", "-x", "-o", dir, "-")
	tic.Stdin = strings.NewReader(termSource)
	if out, e := tic.CombinedOutput(); e != nil {
		return "", fmt.Errorf("compile terminfo: %w %s", e, out)
	}
	var edits []settingsEdit
	// ncurses uses a hexadecimal directory on case-insensitive volumes.
	// Store both layouts for accounts mounted on a different OS over SSH.
	for _, name := range []string{termName, "saurus"} {
		letter := name[:1]
		hex := fmt.Sprintf("%02x", name[0])
		data, e := os.ReadFile(filepath.Join(dir, hex, name))
		if os.IsNotExist(e) {
			data, e = os.ReadFile(filepath.Join(dir, letter, name))
		}
		if e != nil {
			return "", e
		}
		for _, part := range []string{letter, hex} {
			parent := filepath.Join(t.directory, part)
			for _, path := range []string{t.directory, parent} {
				if st, e := os.Lstat(path); e == nil && !st.IsDir() {
					return "", fmt.Errorf("expected directory %q", path)
				} else if e != nil && !os.IsNotExist(e) {
					return "", e
				}
			}
			edit, e := inspectSettings(filepath.Join(parent, name))
			if e != nil {
				return "", e
			}
			if bytes.Equal(data, edit.before) {
				continue
			}
			if edit.before != nil && (len(edit.before) < 13 || !bytes.HasPrefix(edit.before[12:], []byte(termName+"|"))) {
				return "", fmt.Errorf("refusing to replace unrelated file %s", edit.path)
			}
			edit.after = data
			edit.mode = 0644
			edits = append(edits, edit)
		}
	}
	if len(edits) == 0 {
		return "already installed", nil
	}
	if dry {
		return "would install", nil
	}
	if t.config == "" {
		for _, edit := range edits {
			if e := os.MkdirAll(filepath.Dir(edit.path), 0755); e != nil {
				return "", e
			}
		}
	}
	return "installed", applySettings(edits)
}

// Detect any change to a generated guard, including additional directives.
// Never silently replace user-maintained SSH options.
func managedGuard(data []byte) bool {
	if data == nil || bytes.Equal(data, termGuard(nil)) {
		return true
	}
	_, names, ok := strings.Cut(string(data), "\nMatch host *,!")
	if !ok {
		return false
	}
	names, _, ok = strings.Cut(names, matchTerm)
	if !ok {
		return false
	}
	hosts := strings.Split(names, ",!")
	for _, name := range hosts {
		if !exactHost.MatchString(name) {
			return false
		}
	}
	return bytes.Equal(data, termGuard(hosts))
}
func changeTermGuard(t termPaths, hosts []string, remove, dry bool, result M) error {
	if !filepath.IsAbs(t.guard) || strings.ContainsAny(t.guard, "\"\\\n\r\t$%*?[]") {
		return fmt.Errorf("cannot safely include %q", t.guard)
	}
	guard, e := inspectSettings(t.guard)
	if e != nil {
		return e
	}
	if !managedGuard(guard.before) {
		return fmt.Errorf("preserving modified guard %q", t.guard)
	}
	var edits []settingsEdit
	status := "absent"
	if !remove {
		guard.after = termGuard(hosts)
		status = "already current"
		if !bytes.Equal(guard.before, guard.after) {
			status = "written"
			edits = append(edits, guard)
		}
	} else if guard.before != nil {
		status = "removed"
		edits = append(edits, guard)
	}
	result["guard"] = M{"path": t.guard, "status": status}
	if t.config != "" {
		config, e := inspectSettings(t.config)
		if e != nil {
			return e
		}
		header := []byte(t.header())
		state := "absent"
		if remove {
			if bytes.HasPrefix(config.before, header) {
				state = "removed"
				config.after = config.before[len(header):]
				edits = append(edits, config)
			} else if bytes.Contains(config.before, []byte(t.guard)) {
				return fmt.Errorf("preserving modified Include in %s", t.config)
			}
		} else if bytes.HasPrefix(config.before, header) {
			state = "already first"
		} else {
			if bytes.Contains(config.before, []byte(t.guard)) {
				return fmt.Errorf("unexpected existing Include in %s", t.config)
			}
			state = "added"
			config.after = append(header, config.before...)
			edits = append(edits, config)
		}
		result["include"] = M{"config_file": t.config, "status": state, "comment_line": guardComment, "include_line": strings.TrimSpace(strings.TrimPrefix(t.header(), guardComment))}
	} else if !remove {
		if !t.included() {
			return fmt.Errorf("the system ssh_config does not include %s", t.guard)
		}
		if !dry {
			if e := os.MkdirAll(filepath.Dir(t.guard), 0755); e != nil {
				return e
			}
		}
		for i := range edits {
			edits[i].mode = 0644
		}
	}
	if remove {
		slices.Reverse(edits)
	}
	if dry {
		return nil
	}
	return applySettings(edits)
}

func setupTerm(t termPaths, remove, dry, entryOnly bool) (M, error) {
	result := M{"dry_run": dry}
	if t.config == "" && !dry && os.Geteuid() != 0 {
		return result, fmt.Errorf("system-wide setup requires root")
	}
	if !remove {
		state, e := installTermEntry(t, dry)
		if e != nil {
			return result, e
		}
		result["entry"] = M{"directory": t.directory, "status": state}
		if entryOnly {
			return result, nil
		}
	}
	var hosts []string
	if t.hosts != "" && !remove {
		edit, e := inspectSettings(t.hosts)
		if e != nil {
			return result, e
		}
		hosts, e = hostNames(edit.before)
		if e != nil {
			return result, e
		}
	}
	if !remove {
		probe := probeTermGuard(hosts)
		if !flag(probe, "guard_works_alone", false) {
			return result, fmt.Errorf("could not verify OpenSSH SetEnv support. SSH configuration was left unchanged")
		}
		if !dry {
			result["verification"] = M{"ssh_version": probe["ssh_version"], "ssh_supports_setenv": true, "guard_works_alone": true, "message": "The generated guard passed the isolated SSH check."}
		}
	}
	return result, changeTermGuard(t, hosts, remove, dry, result)
}

func changeTermHosts(t termPaths, args, extra []string, dry bool) (M, error) {
	edit, e := inspectSettings(t.hosts)
	if e != nil {
		return nil, e
	}
	hosts, e := hostNames(edit.before)
	if e != nil {
		return nil, e
	}
	if len(args) == 1 && (args[0] == "list" || args[0] == "ls") && len(extra) == 0 {
		return M{"file": edit.path, "hosts": hosts}, nil
	}
	if len(args) != 2 || (args[0] != "install" && args[0] != "forget") || (args[0] == "forget" && len(extra) > 0) {
		return nil, fmt.Errorf("use terminfo host ls, install DESTINATION [-- SSH_OPTIONS...] or forget HOST")
	}
	dest, e := parseSSH(args[1])
	if e != nil || !exactHost.MatchString(dest.host) || args[0] == "forget" && (dest.port != "" || dest.user != "") {
		return nil, fmt.Errorf("expected a literal host name")
	}
	name := strings.ToLower(dest.host)
	guard, e := inspectSettings(t.guard)
	if e != nil {
		return nil, e
	}
	if guard.before != nil && !bytes.Equal(guard.before, termGuard(hosts)) {
		return nil, fmt.Errorf("guard and host list disagree, run saurus terminfo setup")
	}
	if args[0] == "forget" {
		hosts = slices.DeleteFunc(hosts, func(x string) bool { return x == name })
	} else {
		names := []string{name}
		if !dry {
			flags := slices.Clone(extra)
			if dest.port != "" {
				flags = append(flags, "-p", dest.port)
			}
			flags = append(flags, "--", dest.user+dest.host)
			resolved, e := exec.Command("ssh", append([]string{"-G", "-T"}, flags...)...).Output()
			if e != nil {
				return nil, fmt.Errorf("resolve SSH destination: %w", e)
			}
			for line := range strings.Lines(string(resolved)) {
				parts := strings.Fields(line)
				if len(parts) == 2 && parts[0] == "hostname" && exactHost.MatchString(parts[1]) {
					names = append(names, strings.ToLower(parts[1]))
				}
			}
			cmd := exec.Command("ssh", append(append([]string{"-T"}, flags...), `tic -x -o "$HOME/.terminfo" -`)...)
			cmd.Stdin = strings.NewReader(termSource)
			cmd.Stderr = os.Stderr
			if e := cmd.Run(); e != nil {
				return nil, fmt.Errorf("remote tic: %w", e)
			}
		}
		hosts = append(hosts, names...)
		slices.Sort(hosts)
		hosts = slices.Compact(hosts)
	}
	if len(hosts) > 0 {
		edit.after = []byte(strings.Join(hosts, "\n") + "\n")
	}
	var edits []settingsEdit
	if !bytes.Equal(edit.before, edit.after) {
		edits = append(edits, edit)
	}
	if guard.before != nil {
		guard.after = termGuard(hosts)
		if !bytes.Equal(guard.before, guard.after) {
			edits = append(edits, guard)
		}
	}
	if !dry {
		if e = applySettings(edits); e != nil {
			return nil, e
		}
	}
	return M{"file": edit.path, "hosts": hosts, "dry_run": dry}, nil
}

func terminfoCommand(args []string, options map[string]string, extra []string) error {
	if len(args) == 0 {
		args = []string{"status"}
	}
	verb := args[0]
	if verb != "host" && (len(args) != 1 || len(extra) > 0) {
		return fmt.Errorf("unexpected terminfo arguments")
	}
	for k, v := range options {
		if v != "true" && v != "false" {
			return fmt.Errorf("unexpected terminfo option %s", k)
		}
		if k == "--json" || k == "--entry-only" && verb == "setup" || k == "--dry-run" && (verb == "setup" || verb == "remove" || verb == "host") || k == "--system" && (verb == "setup" || verb == "remove") {
			continue
		}
		return fmt.Errorf("unsupported terminfo option %s", k)
	}
	t := localTermPaths(options["--system"] == "true")
	dry := options["--dry-run"] == "true"
	var result M
	var err error
	switch verb {
	case "show":
		fmt.Print(termSource)
		return nil
	case "status":
		result, err = termStatus(t)
	case "setup", "remove":
		result, err = setupTerm(t, verb == "remove", dry, options["--entry-only"] == "true")
	case "host":
		result, err = changeTermHosts(t, args[1:], extra, dry)
	default:
		return fmt.Errorf("use saurus terminfo status, setup, remove, show or host")
	}
	if result == nil {
		return err
	}
	if options["--json"] == "true" {
		fmt.Println(string(encoded(result)))
		return err
	}
	if dry {
		fmt.Println("Dry run. No changes will be made.")
	}
	switch verb {
	case "status":
		fmt.Println(result["conclusion"])
		fmt.Println("Entry       ", first(str(result, "entry"), "missing"))
		fmt.Println("SSH         ", result["ssh_version"])
		fmt.Println("User guard  ", result["guard_file_state"], result["guard_file"])
		fmt.Println("System guard", result["system_guard_state"], result["system_guard_file"])
		if fix := str(result, "fix"); fix != "" {
			fmt.Println("To configure this account, run", fix)
		}
	case "host":
		names, _ := result["hosts"].([]string)
		for _, name := range names {
			fmt.Println(name)
		}
		if len(names) == 0 {
			fmt.Println("No hosts recorded.")
		}
	default:
		for _, key := range []string{"entry", "guard", "include"} {
			item := obj(result, key)
			if len(item) > 0 {
				fmt.Println(key, str(item, "status"), first(str(item, "directory"), str(item, "path"), str(item, "config_file")))
			}
		}
		if check := str(obj(result, "verification"), "message"); check != "" {
			fmt.Println(check)
		}
	}
	return err
}
