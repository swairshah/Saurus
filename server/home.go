package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/google/uuid"
)

const homeVariable = "SAURUS_HOME_SERVER"

type homeChoice struct {
	Local    bool   `json:"this_machine"`
	Label    string `json:"label"`
	Endpoint string `json:"endpoint"`
	HostID   string `json:"host_id"`
	Source   string `json:"source"`
}

func (h homeChoice) name() string { return first(h.Label, "this machine") }
func homePath() string            { return filepath.Join(stateDir(), "home.json") }
func thisMachine() homeChoice {
	return homeChoice{Local: true, Endpoint: "unix://" + socketPath(), Source: "default"}
}

func specifiedHome(address, label string) (homeChoice, error) {
	address = normalizeHostEndpoint(address)
	if _, err := hostTarget(address); err != nil {
		return homeChoice{}, err
	}
	if !socketEndpoint(address) && !strings.Contains(address, "://") {
		address = "ssh://" + address
	}
	if label == "" {
		if socketEndpoint(address) {
			label = filepath.Base(address)
		} else if u, err := url.Parse(address); err == nil {
			label = u.Hostname()
		}
	}
	if label == "" || strings.TrimSpace(label) != label || strings.IndexFunc(label, unicode.IsControl) >= 0 {
		return homeChoice{}, errors.New("expected a home name")
	}
	return homeChoice{Label: label, Endpoint: address, Source: "file"}, nil
}

func readHome() (homeChoice, error) {
	if override := os.Getenv(homeVariable); override != "" {
		h, err := specifiedHome(override, "")
		h.Source = "env"
		return h, err
	}
	edit, err := inspectSettings(homePath())
	if err != nil {
		return homeChoice{}, err
	}
	if edit.before == nil {
		return thisMachine(), nil
	}
	var h homeChoice
	if json.Unmarshal(edit.before, &h) != nil || h.Local || h.HostID == "" || h.Source != "file" {
		return h, fmt.Errorf("invalid home settings in %s", homePath())
	}
	if _, err = specifiedHome(h.Endpoint, h.Label); err != nil {
		return h, err
	}
	return h, nil
}

func hostTimeout(options map[string]string) (time.Duration, error) {
	timeout, err := time.ParseDuration(first(options["--timeout"], "10s"))
	if err != nil || timeout <= 0 {
		return 0, errors.New("expected a positive --timeout duration")
	}
	return timeout, nil
}

// Keep the status check and writes on the same authenticated connection. The
// bridge speaks the public API over Unix sockets, TLS or OpenSSH. The process
// deadline bounds the handshake, the exchange and a stalled SSH child.
type directoryLink struct {
	cmd    *exec.Cmd
	in     io.WriteCloser
	out    *json.Decoder
	cancel context.CancelFunc
	ctx    context.Context
	status M
	seq    int
}

func (l *directoryLink) close() {
	if l == nil {
		return
	}
	l.in.Close()
	l.cancel()
	l.cmd.Wait()
}

func (l *directoryLink) call(method string, p M) (M, error) {
	l.seq++
	id := fmt.Sprint(l.seq)
	if e := json.NewEncoder(l.in).Encode(M{"type": "request", "id": id, "method": method, "payload": p}); e != nil {
		return nil, e
	}
	for {
		var msg M
		if err := l.out.Decode(&msg); err != nil {
			if l.ctx.Err() != nil {
				return nil, l.ctx.Err()
			}
			return nil, err
		}
		if str(msg, "type") != "response" || str(msg, "id") != id {
			continue
		}
		if reason := obj(msg, "error"); len(reason) > 0 {
			return nil, errors.New(first(str(reason, "message"), "request refused"))
		}
		return obj(msg, "payload"), nil
	}
}

func directoryConnect(parent context.Context, h homeChoice, auto bool) (*directoryLink, error) {
	exe, e := os.Executable()
	if e != nil {
		return nil, e
	}
	ctx, cancel := context.WithCancel(parent)
	args := []string{"bridge", "--raw"}
	if !h.Local {
		if _, err := hostTarget(h.Endpoint); err != nil {
			cancel()
			return nil, err
		}
		addr := normalizeHostEndpoint(h.Endpoint)
		if !socketEndpoint(addr) && !strings.Contains(addr, "://") {
			addr = "ssh://" + addr
		}
		args = append([]string{"-S", addr}, args...)
	}
	if !auto || !h.Local {
		args = append(args, "--autostart=false")
	}
	cmd := exec.CommandContext(ctx, exe, args...)
	cmd.Env = append(os.Environ(), "SAURUS_SSH_BATCH=1")
	in, e := cmd.StdinPipe()
	if e != nil {
		cancel()
		return nil, e
	}
	out, e := cmd.StdoutPipe()
	if e != nil {
		in.Close()
		cancel()
		return nil, e
	}
	if e = cmd.Start(); e != nil {
		cancel()
		return nil, e
	}
	link := &directoryLink{cmd: cmd, in: in, out: json.NewDecoder(out), ctx: ctx, cancel: cancel}
	link.status, e = link.call("server.status", M{})
	if e != nil || str(link.status, "host_id") == "" {
		link.close()
		if e == nil {
			e = errors.New("server did not report its identity")
		}
		if socketEndpoint(h.Endpoint) {
			if _, err := os.Stat(socketURLPath(h.Endpoint)); os.IsNotExist(err) {
				e = errors.New("no socket at this path")
			}
		}
		return nil, e
	}
	return link, nil
}

// The host identity belongs to a profile even when saving sessions is off.
// Migrate the previous identifier from the saved state when available.
func (d *Server) persistentHostID() error {
	path := filepath.Join(stateDir(), "host-id")
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		if d.opts.noRestore {
			var old struct {
				HostID string `json:"host_id"`
			}
			if data, e := os.ReadFile(filepath.Join(stateDir(), "state.json")); e == nil && json.Unmarshal(data, &old) == nil && uuid.Validate(old.HostID) == nil {
				d.HostID = old.HostID
			}
		}
		if d.HostID == "" {
			d.HostID = uuid.NewString()
		}
		return writeUnit(path, []byte(d.HostID+"\n"))
	}
	if err != nil {
		return err
	}
	id := strings.TrimSpace(string(b))
	if uuid.Validate(id) != nil {
		return fmt.Errorf("invalid host identity in %s", path)
	}
	d.HostID = id
	return nil
}

func homeLock(ctx context.Context) (func(), error) {
	if e := os.MkdirAll(stateDir(), 0700); e != nil {
		return nil, e
	}
	if st, e := os.Lstat(stateDir()); e != nil || !st.IsDir() || st.Mode().Perm()&0077 != 0 {
		return nil, fmt.Errorf("home directory must be private: %s", stateDir())
	}
	f, e := os.OpenFile(filepath.Join(stateDir(), "directory.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return nil, e
	}
	for {
		err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { f.Close() }, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			f.Close()
			return nil, err
		}
		select {
		case <-ctx.Done():
			f.Close()
			return nil, ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
	}
}

func homeCLI(args []string, opts map[string]string) error {
	timeout, e := hostTimeout(opts)
	if e != nil {
		return e
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	release, e := homeLock(ctx)
	if e != nil {
		return e
	}
	defer release()
	if len(args) > 0 {
		if os.Getenv(homeVariable) != "" {
			return fmt.Errorf("unset %s before changing the home server", homeVariable)
		}
		if len(args) == 1 && args[0] == "unset" {
			if e = os.Remove(homePath()); e != nil && !os.IsNotExist(e) {
				return e
			}
			fmt.Println("Home is this machine again.")
			return nil
		}
		if len(args) != 2 || args[0] != "set" {
			return errors.New("use home set ENDPOINT [--label NAME] or home unset")
		}
		h, err := specifiedHome(args[1], opts["--label"])
		if err != nil {
			return err
		}
		remote, err := directoryConnect(ctx, h, false)
		if err != nil {
			return fmt.Errorf("cannot reach %s, home unchanged: %w", h.name(), err)
		}
		defer remote.close()
		h.HostID = str(remote.status, "host_id")
		if err = writeUnit(homePath(), encoded(h)); err != nil {
			return err
		}
		fmt.Printf("Home is now %s (%s), reached at %s.\n", h.name(), h.HostID, h.Endpoint)
		return nil
	}
	h, e := readHome()
	if e != nil {
		return e
	}
	link, e := directoryConnect(ctx, h, opts["--autostart"] != "false")
	if e != nil {
		return fmt.Errorf("home %s is unreachable: %w", h.name(), e)
	}
	defer link.close()
	id := str(link.status, "host_id")
	if h.HostID != "" && id != h.HostID {
		return fmt.Errorf("home %s has a different host ID", h.name())
	}
	identity, e := link.call("server.whoami", M{})
	if e != nil {
		return e
	}
	account := first(str(identity, "account"), str(obj(identity, "account"), "login_name"))
	principal := obj(identity, "principal")
	cfg := obj(link.status, "config")
	if opts["--json"] == "true" {
		return json.NewEncoder(os.Stdout).Encode(M{"home": h, "principal": principal, "account": account, "config": cfg})
	}
	fmt.Printf("home:      %-34s %s\nhost:      %s\nyou:       %s over %s, acting as %s\nconfig:    generation %v\n", h.name(), h.Endpoint, id, str(principal, "display"), str(principal, "transport"), account, cfg["generation"])
	fmt.Println("from:     ", map[string]string{"env": homeVariable, "file": homePath(), "default": "this machine"}[h.Source])
	return nil
}
