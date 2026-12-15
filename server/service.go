package main

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
)

type serviceManager struct {
	dir, executable string
	run             func(string, ...string) error
}

func unitText(body string) []byte {
	return []byte(fmt.Sprintf("# Managed by Saurus %x\n%s", sha256.Sum256([]byte(body)), body))
}

func managedUnit(path string) ([]byte, error) {
	st, e := os.Lstat(path)
	if os.IsNotExist(e) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	if !st.Mode().IsRegular() || st.Size() > 1<<20 {
		return nil, fmt.Errorf("refusing to change %s", path)
	}
	data, e := os.ReadFile(path)
	if e != nil {
		return nil, e
	}
	_, body, ok := bytes.Cut(data, []byte("\n"))
	if !ok || !bytes.Equal(data, unitText(string(body))) {
		return nil, fmt.Errorf("%s is user-managed or edited", path)
	}
	return data, nil
}

func writeUnit(path string, data []byte) error {
	f, e := os.CreateTemp(filepath.Dir(path), ".saurus-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	_, e = f.Write(data)
	closeErr := f.Close()
	if e != nil {
		return e
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func serviceArgs(args []string) error {
	opts := map[string]string{}
	for i := 0; i < len(args); i++ {
		key, val, set := strings.Cut(args[i], "=")
		switch key {
		case "--block-dir", originFlag, "--tailscale-hostname", "--tailscale-auth-key-file", "--tailscale-control-url", "--tailscale-advertise-tag", "--config", "--max-sessions", "--max-windows", "--max-blocks", "--max-panes", "--log-format", "--log-level", "--log-max-size":
			if !set {
				i++
				if i == len(args) {
					return fmt.Errorf("missing value for %s", key)
				}
				val = args[i]
			}
			if key == "--tailscale-auth-key-file" && !filepath.IsAbs(val) {
				return fmt.Errorf("service enrollment requires an absolute file path")
			}
			if (key == "--config" || key == "--block-dir") && !filepath.IsAbs(val) {
				return fmt.Errorf("service config path must be absolute")
			}
		case "--block-plugin-reload", "--tailscale", "--tailscale-allow-tailnet-members", "--tailscale-outbound", "--no-fs", "--restore", "--exit-empty":
			if !set {
				val = "true"
			}
		default:
			return fmt.Errorf("unsupported service argument %q", key)
		}
		// The argument list is consumed by systemd in its own working directory.
		// Parsing the path should not modify this process's profile.
		if key != "--config" {
			if key == "--block-dir" && opts[key] != "" {
				val = opts[key] + "\x00" + val
			}
			if key == originFlag {
				if _, e := normalizeOrigin(val, true); e != nil {
					return e
				}
			}
			if (key == originFlag || key == "--tailscale-advertise-tag") && opts[key] != "" {
				val = opts[key] + "," + val
			}
			opts[key] = val
		}
	}
	_, e := parseServerOptions(opts)
	return e
}

func serviceUnits(executable string, args []string) (map[string][]byte, error) {
	if !filepath.IsAbs(executable) {
		return nil, fmt.Errorf("service executable must be an absolute path")
	}
	if e := serviceArgs(args); e != nil {
		return nil, e
	}
	quote := strings.NewReplacer("%", "%%", "$", "$$")
	words := []string{}
	for _, arg := range append([]string{executable, "server", "run"}, args...) {
		if strings.ContainsAny(arg, "\x00\r\n") {
			return nil, fmt.Errorf("invalid systemd argument")
		}
		words = append(words, strconv.Quote(quote.Replace(arg)))
	}
	return map[string][]byte{
		"saurus.socket": unitText(`[Unit]
Description=Saurus terminal socket

[Socket]
ListenStream=%h/.local/state/saurus/server.sock
SocketMode=0600
DirectoryMode=0700
RemoveOnStop=yes

[Install]
WantedBy=sockets.target
`),
		"saurus.service": unitText(`[Unit]
Description=Saurus terminal server
Requires=saurus.socket
After=saurus.socket

[Service]
Type=exec
UMask=0077
Environment="SAURUS_HOME=%h/.local/state/saurus"
Environment="SAURUS_SOCKET=%h/.local/state/saurus/server.sock"
ExecStart=` + strings.Join(words, " ") + `
Restart=on-failure
RestartSec=2
`)}, nil
}

func (m serviceManager) change(install, sessionOnly, dry bool, args []string) (M, error) {
	units, e := serviceUnits(m.executable, args)
	if e != nil {
		return nil, e
	}
	names := []string{"saurus.socket", "saurus.service"}
	old := map[string][]byte{}
	for _, name := range names {
		data, e := managedUnit(filepath.Join(m.dir, name))
		if e != nil {
			return nil, e
		}
		old[name] = data
	}
	result := M{"directory": m.dir, "installed": install, "dry_run": dry}
	if dry {
		if install {
			result["service"] = string(units[names[1]])
			result["socket"] = string(units[names[0]])
		}
		return result, nil
	}
	systemctl := func(a ...string) error { return m.run("systemctl", append([]string{"--user"}, a...)...) }
	if install {
		if e = os.MkdirAll(m.dir, 0700); e != nil {
			return nil, e
		}
		changed := []string{}
		rollback := func() {
			for _, name := range changed {
				path := filepath.Join(m.dir, name)
				if old[name] == nil {
					os.Remove(path)
				} else {
					writeUnit(path, old[name])
				}
			}
		}
		for _, name := range names {
			if bytes.Equal(old[name], units[name]) {
				continue
			}
			if e = writeUnit(filepath.Join(m.dir, name), units[name]); e != nil {
				rollback()
				return nil, e
			}
			changed = append(changed, name)
		}
		if e = systemctl("daemon-reload"); e != nil {
			rollback()
			return nil, e
		}
		if e = systemctl("enable", "--now", "saurus.socket"); e != nil {
			return nil, e
		}
		if !sessionOnly {
			err := m.run("loginctl", "--no-ask-password", "enable-linger", accountName())
			result["linger_enabled"] = err == nil
			if err != nil {
				result["warning"] = "Account lingering could not be enabled. The socket will start at login."
			}
		}
		result["updated"] = changed
	} else if old[names[0]] != nil || old[names[1]] != nil {
		if old[names[0]] != nil {
			if e = systemctl("disable", "--now", "saurus.socket"); e != nil {
				return nil, e
			}
		}
		if old[names[1]] != nil {
			if e = systemctl("stop", "saurus.service"); e != nil {
				return nil, e
			}
		}
		for _, name := range names {
			if old[name] != nil {
				if e = os.Remove(filepath.Join(m.dir, name)); e != nil {
					return nil, e
				}
			}
		}
		if e = systemctl("daemon-reload"); e != nil {
			return nil, e
		}
	}
	return result, nil
}

func serviceCommand(args []string, options map[string]string, flags []string) error {
	verb := args[1]
	if len(args) > 3 || verb == "uninstall" && len(flags) > 0 {
		return fmt.Errorf("use saurus server %s [ssh://HOST]", verb)
	}
	enabled := func(k string) bool { return options[k] == "true" }
	for key := range options {
		if !slices.Contains([]string{"--user", "--dry-run", "--yes", "--json", "-S", "--server"}, key) {
			return fmt.Errorf("unsupported service flag %s", key)
		}
	}
	endpoint := first(options["-S"], options["--server"])
	if len(args) == 3 {
		if endpoint != "" {
			return fmt.Errorf("specify only one remote address")
		}
		endpoint = args[2]
	}
	if endpoint != "" {
		if !strings.HasPrefix(endpoint, "ssh://") {
			return fmt.Errorf("remote service management requires an ssh:// address")
		}
		if _, e := parseSSH(endpoint); e != nil {
			return e
		}
		remote := []string{"server", verb}
		for _, key := range []string{"--user", "--json", "--dry-run"} {
			if enabled(key) {
				remote = append(remote, key)
			}
		}
		if len(flags) > 0 {
			remote = append(append(remote, "--"), flags...)
		}
		if !enabled("--yes") && !enabled("--dry-run") {
			fmt.Fprintf(os.Stderr, "Run %s on %s? [y/N] ", remoteCommand(remote), endpoint)
			var input string
			if _, e := fmt.Fscanln(os.Stdin, &input); e != nil || !strings.EqualFold(input, "y") && !strings.EqualFold(input, "yes") {
				return fmt.Errorf("cancelled")
			}
		}
		return sshRun(endpoint, "server", verb, remote, nil, false, false, nil)
	}
	if runtime.GOOS != "linux" {
		return fmt.Errorf("service management requires Linux with a systemd user manager")
	}
	exe, e := os.Executable()
	if e != nil {
		return e
	}
	dir, e := os.UserConfigDir()
	if e != nil {
		return e
	}
	m := serviceManager{filepath.Join(dir, "systemd", "user"), exe, func(program string, args ...string) error {
		cmd := exec.Command(program, args...)
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("%s %s: %w", program, strings.Join(args, " "), err)
		}
		return nil
	}}
	result, e := m.change(verb == "install", enabled("--user"), enabled("--dry-run"), flags)
	if e != nil {
		return e
	}
	if enabled("--json") || enabled("--dry-run") {
		fmt.Println(string(encoded(result)))
	} else {
		if verb == "install" {
			fmt.Println("Enabled saurus.socket for this account.")
		} else {
			fmt.Println("Removed Saurus-managed units for this account.")
		}
		if warning := str(result, "warning"); warning != "" {
			fmt.Fprintln(os.Stderr, warning)
		}
	}
	return nil
}
