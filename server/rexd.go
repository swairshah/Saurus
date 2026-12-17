package main

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
)

// Keep rexd's registry, plugin builds, daemon lock and logs independent of
// the user's Rex installation. Only rexd and its helpers get a private PATH.
func rexdRoot() string { return filepath.Join(stateDir(), "rexd") }

func rexdEnv() map[string]string {
	root := rexdRoot()
	bin := filepath.Join(root, "bin")
	return map[string]string{
		"REX_BIN_DIR":    bin,
		"REXD_REX":       filepath.Join(bin, "rex"),
		"REX_CONFIG":     configPath(),
		"XDG_DATA_HOME":  filepath.Join(root, "data"),
		"XDG_STATE_HOME": filepath.Join(root, "state"),
		"PATH":           bin + string(os.PathListSeparator) + os.Getenv("PATH"),
	}
}

// rexd uses REXD_REX. rex-stack independently looks for REX_BIN_DIR/rex.
// Update this link atomically if the app has been moved since setup.
func rexdLink(bin string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	exe, err = filepath.EvalSymlinks(exe)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(bin, 0700); err != nil {
		return err
	}
	dest := filepath.Join(bin, "rex")
	if current, err := os.Readlink(dest); err == nil {
		if current == exe {
			return nil
		}
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("expected a private rex symlink at %s: %w", dest, err)
	}
	dir, err := os.MkdirTemp(bin, ".setup-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	link := filepath.Join(dir, "rex")
	if err := os.Symlink(exe, link); err != nil {
		return err
	}
	return os.Rename(link, dest)
}

func rexdCLI(args []string) error {
	if len(args) > 0 && args[0] == "background" {
		return rexdBackground(args[1:])
	}
	if len(args) > 0 && args[0] == "teardown" {
		if _, err := os.Stat(rexdMarker()); err == nil {
			if err := rexdBackground([]string{"off"}); err != nil {
				return err
			}
		}
	}
	program, err := findRexd()
	if err != nil {
		return err
	}
	env := rexdEnv()
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	env["REXD_REX"] = exe
	if len(args) > 0 && args[0] == "setup" {
		if err := rexdLink(env["REX_BIN_DIR"]); err != nil {
			return err
		}
		// A background login service is an explicit choice. A pinned socket
		// also lets a separately launched daemon reach the right server.
		args = append([]string{"setup", "--no-service", "--server", "unix://" + socketPath()}, args[1:]...)
	}
	return syscall.Exec(program, append([]string{"rexd"}, args...), rexdEnvironment(env))
}

func rexdEnvironment(env map[string]string) []string {
	var result []string
	for _, pair := range os.Environ() {
		key, _, _ := strings.Cut(pair, "=")
		switch key {
		case "SAURUS_BLOCK", "SAURUS_CLIENT", "REX_SESSION", "REX_BLOCK", "REX_CLIENT", "REX_SERVER":
			continue
		}
		if _, replaced := env[key]; !replaced {
			result = append(result, pair)
		}
	}
	for key, value := range env {
		result = append(result, key+"="+value)
	}
	return result
}

// Only a configured Saurus profile advertises pane context. Ordinary shells
// retain their PATH and XDG directories. Plugin executables inherit the same
// isolated registry and state as the daemon that installed them.
func rexdContext(command string) map[string]string {
	bin := filepath.Join(rexdRoot(), "bin")
	if _, err := os.Readlink(filepath.Join(bin, "rex")); err != nil {
		return nil
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(configPath()), "rexd.lua")); err != nil {
		return nil
	}
	env := rexdEnv()
	if strings.HasPrefix(filepath.Clean(command), filepath.Join(env["XDG_DATA_HOME"], "rexd", "plugins")+string(os.PathSeparator)) {
		return env
	}
	return map[string]string{"REX_BIN_DIR": bin}
}

// tui/agent derives its socket name from tmpdir(), the full block ID and a
// PID. The standard macOS per-user temp path exceeds sockaddr_un.sun_path
// once those are appended. Keep both sides of the connection in the original
// directory via a short, private link. Called under the server lock.
func (d *Server) rexdTemp() (string, error) {
	if runtime.GOOS != "darwin" || len(os.TempDir()) <= 20 {
		return "", nil
	}
	if d.rexdTempLink == "" {
		dir, err := os.MkdirTemp("/tmp", "sr")
		if err != nil {
			return "", err
		}
		link := filepath.Join(dir, "t")
		if err := os.Symlink(os.TempDir(), link); err != nil {
			os.Remove(dir)
			return "", err
		}
		d.rexdTempLink = link
	}
	return d.rexdTempLink, nil
}

func (d *Server) removeRexdTempLink() {
	if d.rexdTempLink != "" {
		os.Remove(d.rexdTempLink)
		os.Remove(filepath.Dir(d.rexdTempLink))
		d.rexdTempLink = ""
	}
}
