package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// This supervisor owns one process, never a PID read from another program.
// rexd itself owns the script list, logs, crash recovery and exclusive lock.
type rexdManager struct {
	mu               sync.Mutex
	enabled, closing bool
	child            *exec.Cmd
	exit             chan error
	started, retry   time.Time
	failures         int
	issue            string
}

func rexdMarker() string           { return filepath.Join(rexdRoot(), "background") }
func rexdState(name string) string { return filepath.Join(rexdRoot(), "state", "rexd", name) }

func findRexd() (string, error) {
	if name, err := exec.LookPath("rexd"); err == nil && filepath.IsAbs(name) {
		return name, nil
	}
	// Finder-launched applications generally lack the Homebrew prefix.
	for _, dir := range []string{"/opt/homebrew/bin", "/usr/local/bin", filepath.Join(home(), ".local", "bin")} {
		if name, err := exec.LookPath(filepath.Join(dir, "rexd")); err == nil {
			return name, nil
		}
	}
	return "", fmt.Errorf("install rexd to run background plugins")
}

func rexdConfigured() error {
	raw, err := os.ReadFile(rexdState("state.json"))
	if err != nil {
		return fmt.Errorf("run saurus rexd setup first: %w", err)
	}
	var state struct {
		Settings struct {
			Server string
			Config string `json:"rex_config"`
		}
	}
	if err := json.Unmarshal(raw, &state); err != nil {
		return fmt.Errorf("reading rexd profile: %w", err)
	}
	if state.Settings.Server != "unix://"+socketPath() || state.Settings.Config != configPath() {
		return fmt.Errorf("rexd is configured for a different socket or configuration file. Run saurus rexd setup for this server")
	}
	return nil
}

func rexdLocked() bool {
	file, err := os.Open(rexdState("daemon.lock"))
	if err != nil {
		return false
	}
	defer file.Close()
	// The descriptor is closed immediately, releasing a successful probe.
	return errors.Is(syscall.Flock(int(file.Fd()), syscall.LOCK_SH|syscall.LOCK_NB), syscall.EWOULDBLOCK)
}

func (m *rexdManager) start() error {
	if err := rexdConfigured(); err != nil {
		return err
	}
	program, err := findRexd()
	if err != nil {
		return err
	}
	if rexdLocked() {
		return fmt.Errorf("a separate rexd daemon is running. Stop it before enabling background plugins")
	}
	env := rexdEnv()
	if err := rexdLink(env["REX_BIN_DIR"]); err != nil {
		return err
	}
	helper, err := os.Executable()
	if err != nil {
		return err
	}
	env["REXD_REX"] = helper
	env["PATH"] += string(os.PathListSeparator) + filepath.Dir(program)
	cmd := exec.Command(program, "daemon")
	cmd.Dir = rexdRoot()
	cmd.Env = rexdEnvironment(env)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		return err
	}
	m.child, m.started, m.issue = cmd, time.Now(), ""
	done := make(chan error, 1)
	m.exit = done
	go func() { done <- cmd.Wait() }()
	return nil
}

func (m *rexdManager) stop() {
	if m.child == nil {
		return
	}
	_ = m.child.Process.Signal(syscall.SIGTERM)
	select {
	case <-m.exit:
	case <-time.After(5 * time.Second):
		_ = m.child.Process.Kill()
		<-m.exit
	}
	m.child, m.exit = nil, nil
}

func (m *rexdManager) failed(err error) {
	m.failures = min(m.failures+1, 6)
	delay := time.Second << (m.failures - 1)
	m.retry, m.issue = time.Now().Add(delay), err.Error()
	slog.Warn("background rexd unavailable", "error", err, "retry_in", delay)
}

// Run outside the terminal lock. Stopping the daemon can involve its
// scripts draining pending RPCs through this same server.
func (m *rexdManager) refresh() {
	if !m.mu.TryLock() {
		return
	}
	defer m.mu.Unlock()
	if !m.enabled || m.closing {
		return
	}
	if m.child != nil {
		select {
		case err := <-m.exit:
			m.child, m.exit = nil, nil
			if time.Since(m.started) > time.Minute {
				m.failures = 0
			}
			if err == nil {
				err = errors.New("rexd exited")
			}
			m.failed(err)
		default:
		}
		return
	}
	if time.Now().Before(m.retry) {
		return
	}
	if err := m.start(); err != nil {
		m.failed(err)
	}
}

func (m *rexdManager) restore() {
	data, err := os.ReadFile(rexdMarker())
	m.enabled = err == nil && string(data) == "enabled\n"
	m.refresh()
}

func (m *rexdManager) close() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.closing = true
	m.stop()
}

func (m *rexdManager) control(peer *Peer, operation string) (M, error) {
	if peer == nil || peer.local == nil || peer.remote != nil || peer.origin != "" {
		return nil, &requestError{"forbidden", "manage background plugins from the local server socket", 403}
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closing {
		return nil, fmt.Errorf("server is stopping")
	}
	switch operation {
	case "on":
		if m.child == nil {
			if err := m.start(); err != nil {
				return nil, err
			}
			if err := writeUnit(rexdMarker(), []byte("enabled\n")); err != nil {
				m.stop()
				return nil, err
			}
		}
		m.enabled = true
	case "off":
		if err := os.Remove(rexdMarker()); err != nil && !os.IsNotExist(err) {
			return nil, err
		}
		m.enabled, m.issue, m.failures = false, "", 0
		m.stop()
	case "status":
	default:
		return nil, badRequest("expected on, off or status")
	}
	status := M{"enabled": m.enabled, "state": "off", "configured": rexdConfigured() == nil}
	if m.child != nil {
		status["state"] = "starting"
		pid, _ := os.ReadFile(rexdState("daemon.pid"))
		if strings.TrimSpace(string(pid)) == strconv.Itoa(m.child.Process.Pid) && rexdLocked() {
			status["state"], status["pid"] = "running", m.child.Process.Pid
		}
	} else if rexdLocked() {
		status["state"] = "external"
	} else if m.enabled {
		status["state"] = "retrying"
	}
	if m.issue != "" {
		status["error"] = m.issue
	}
	return status, nil
}

func rexdBackground(args []string) error {
	asJSON := false
	if len(args) > 0 && args[len(args)-1] == "--json" {
		args, asJSON = args[:len(args)-1], true
	}
	if len(args) != 1 || (args[0] != "on" && args[0] != "off" && args[0] != "status") {
		return fmt.Errorf("usage: saurus rexd background on|off|status [--json]")
	}
	conn, err := dial(args[0] == "on")
	if err != nil {
		return fmt.Errorf("cannot reach Saurus Server: %w", err)
	}
	defer conn.Close()
	status, err := publicConnection(conn, "").call("saurus.rexd", M{"operation": args[0]})
	if err != nil {
		return err
	}
	if asJSON {
		return json.NewEncoder(os.Stdout).Encode(status)
	}
	fmt.Println("Background plugins:", status["state"])
	if msg := str(status, "error"); msg != "" {
		fmt.Println(msg)
	}
	return nil
}
