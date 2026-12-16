package main

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"os"
	"os/exec"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"github.com/anmitsu/go-shlex"
	"github.com/gorilla/websocket"
)

const forwardOpenHelp = `Open a service running on the server via a local port.

  saurus forward open [-s SESSION] [-b ADDRESS] [-p PORT] [--url-only] TARGET

TARGET can be a URL, host:port, port, terminal ID or terminal label.
For a terminal, the forward belongs to that terminal's session. If more
than one port is available, choose one from the printed list.

The listener defaults to 127.0.0.1 and an available port. --bind and
--port change those defaults. --bind '*' exposes it on all interfaces.
The command prints the local URL, then opens it unless --url-only is set.
Press Control-C or run saurus forward close ID to stop forwarding.`

const forwardShareHelp = `Make a service on this machine available through a port on the server.

  saurus forward share [-s SESSION] [-b ADDRESS] [-p PORT] TARGET

TARGET can be a URL, host:port or port. A bare port means localhost.
The server listens on 127.0.0.1 and an available port by default.
--bind and --port change those defaults. --bind '*' exposes the service
on all interfaces. The command prints the server-side address or URL.
Press Control-C or run saurus forward close ID to stop forwarding.`

// Keep paths, credentials, queries and fragments local to the CLI. Only
// the TCP host and port belong in the tunnel options and block label.
type forwardTarget struct {
	bind, block, address string
	link                 *url.URL
	share, open          bool
	signIn               bool
	serverName           string
}

func forwardPort(s string) (int, error) {
	n, err := strconv.ParseUint(s, 10, 16)
	if err != nil || n == 0 {
		return 0, fmt.Errorf("port %q must be a number from 1 to 65535", s)
	}
	return int(n), nil
}

func parseForwardTarget(mode, raw string, opts map[string]string) (*forwardTarget, error) {
	if raw == "" || strings.IndexFunc(raw, unicode.IsControl) >= 0 {
		return nil, fmt.Errorf("expected a forwarding target")
	}
	for key := range opts {
		switch key {
		case "--sign-in":
			if mode != "open" || opts[key] != "true" || opts["--url-only"] != "true" {
				return nil, fmt.Errorf("a sign-in forward requires open --url-only")
			}
		case "-p", "--port", "-b", "--bind", "-S", "--server", "-s", "--session", "--timeout", "--autostart", "-C", "--client", "-v", "--verbose", "--color":
		case "--url-only":
			if mode == "share" || opts[key] != "true" && opts[key] != "false" {
				return nil, fmt.Errorf("--url-only is a boolean option for forward open")
			}
		default:
			return nil, fmt.Errorf("unknown forward %s option %s", mode, key)
		}
	}
	bind := first(opts["-b"], opts["--bind"], "127.0.0.1")
	if strings.HasPrefix(bind, "[") && strings.HasSuffix(bind, "]") {
		bind = bind[1 : len(bind)-1]
	}
	if _, err := forwardHost(bind, true); err != nil {
		return nil, err
	}
	port, err := strconv.ParseUint(first(opts["-p"], opts["--port"], "0"), 10, 16)
	if err != nil {
		return nil, fmt.Errorf("listening port must be between 0 and 65535")
	}
	t := &forwardTarget{share: mode == "share", open: mode == "open" && opts["--url-only"] != "true", bind: net.JoinHostPort(bind, strconv.Itoa(int(port)))}
	if opts["--sign-in"] == "true" {
		// The desktop supplies only a socket, never the authorization URL.
		// An explicit redirect must not turn into an arbitrary port or bind.
		target, service, err := net.SplitHostPort(raw)
		n, portErr := forwardPort(service)
		if err != nil || portErr != nil || port < 1024 || n < 1024 || opts["--bind"] != "" || opts["-b"] != "" ||
			(target != "127.0.0.1" && target != "::1" && target != "localhost") {
			return nil, fmt.Errorf("sign-in requires an unprivileged loopback port")
		}
		t.signIn = true
		if target == "::1" {
			t.bind = net.JoinHostPort("::1", strconv.Itoa(int(port)))
		}
	}
	if !t.share {
		t.link = &url.URL{Scheme: "http"}
	}
	host := "localhost"
	var n int
	switch {
	case strings.Contains(raw, "://"):
		u, e := url.Parse(raw)
		if e != nil || u.Scheme == "" || u.Host == "" {
			return nil, fmt.Errorf("invalid forwarding URL")
		}
		switch u.Scheme {
		case "file", "javascript", "data", "about", "blob", "x-apple.systempreferences":
			return nil, fmt.Errorf("unsupported forwarding scheme %q", u.Scheme)
		}
		host = first(u.Hostname(), "localhost")
		if u.Port() != "" || strings.HasSuffix(u.Host, ":") {
			n, err = forwardPort(u.Port())
		} else {
			n = map[string]int{"http": 80, "https": 443, "postgres": 5432, "postgresql": 5432, "mysql": 3306, "redis": 6379, "ssh": 22}[u.Scheme]
			if n == 0 {
				return nil, fmt.Errorf("specify a port for %s", u.Scheme)
			}
		}
		t.link = u
	case !t.share && strings.HasPrefix(raw, "block:"):
		t.block = raw
		return t, nil
	case strings.Contains(raw, ":"):
		h, p, e := net.SplitHostPort(raw)
		if e != nil || h == "" {
			return nil, fmt.Errorf("expected host:port or [IPv6]:port")
		}
		host = h
		n, err = forwardPort(p)
	default:
		n, err = forwardPort(raw)
		if !t.share && (err != nil || strconv.Itoa(n) != raw) {
			t.block = raw
			return t, nil
		}
	}
	if err != nil {
		return nil, err
	}
	host, err = forwardHost(host, false)
	if err != nil {
		return nil, err
	}
	t.address = net.JoinHostPort(host, strconv.Itoa(n))
	return t, nil
}

// A selector may refer to a pane on another session. Scope the lookup
// only when explicitly requested and keep the forward with the pane.
func (t *forwardTarget) resolve(c *websocket.Conn, sid string) (string, error) {
	if t.block == "" {
		return sid, nil
	}
	target, err := cliTarget(c, t.block, "block", sid, "")
	if err != nil || sid != "" && sid != str(target, "session_id") {
		if err == nil {
			err = fmt.Errorf("block %q is in another session", t.block)
		}
		fmt.Fprintln(os.Stderr, err)
		return "", exitStatus(3)
	}
	sid = str(target, "session_id")
	if _, err = rpc(c, "session.attach", M{"session_id": sid}); err != nil {
		return "", err
	}
	view, err := rpc(c, terminal+".ports", M{"session_id": sid, "block_id": target["block_id"]})
	if err != nil {
		return "", err
	}
	t.address, err = blockForwardAddress(t.block, view)
	return sid, err
}

func blockForwardAddress(block string, view M) (string, error) {
	byPort := map[int]string{}
	for _, row := range asMaps(view, "ports") {
		if str(row, "protocol") != "tcp" {
			continue
		}
		port := int(num(row, "port", 0))
		if port <= 0 || port > 65535 {
			continue
		}
		ip := net.ParseIP(str(row, "address"))
		if ip == nil {
			continue
		}
		if ip.IsUnspecified() {
			if ip.To4() != nil {
				ip = net.IPv4(127, 0, 0, 1)
			} else {
				ip = net.IPv6loopback
			}
		}
		// Dual-stack programs often publish two sockets for one port.
		if byPort[port] == "" || ip.Equal(net.IPv4(127, 0, 0, 1)) || ip.IsLoopback() && byPort[port] != "127.0.0.1" {
			byPort[port] = ip.String()
		}
	}
	var ports []int
	for port := range byPort {
		ports = append(ports, port)
	}
	slices.Sort(ports)
	switch len(ports) {
	case 0:
		if str(view, "status") != "ok" {
			return "", fmt.Errorf("no TCP port found in block %q, listener information is %s", block, str(view, "status"))
		}
		return "", fmt.Errorf("no program in block %q is listening on a TCP port", block)
	case 1:
		if !flag(view, "truncated", false) {
			return net.JoinHostPort(byPort[ports[0]], strconv.Itoa(ports[0])), nil
		}
	}
	var choices []string
	for _, port := range ports {
		choices = append(choices, "  saurus forward open "+net.JoinHostPort(byPort[port], strconv.Itoa(port)))
	}
	return "", fmt.Errorf("block %q has %d reported ports, choose one\n%s", block, len(ports), strings.Join(choices, "\n"))
}

func (t *forwardTarget) published(listener string) (string, error) {
	host, port, err := net.SplitHostPort(listener)
	if err != nil || port == "0" {
		return "", fmt.Errorf("missing forwarding listener address")
	}
	if host == "127.0.0.1" {
		host = "localhost"
	}
	if ip := net.ParseIP(host); host == "" || ip != nil && ip.IsUnspecified() {
		host = "localhost"
		if t.share && t.serverName != "" {
			host = t.serverName
		}
	}
	address := net.JoinHostPort(host, port)
	if t.link == nil {
		return address, nil
	}
	link := *t.link
	link.Host = address
	return link.String(), nil
}

// Never run a URL through a shell. A browser which waits for the first
// request must not prevent the forwarding event loop from serving it.
func launchForwardURL(ctx context.Context, link string) error {
	if strings.HasPrefix(link, "https://") || strings.HasPrefix(link, "http://") {
		for _, item := range strings.Split(os.Getenv("BROWSER"), ":") {
			args, err := shlex.Split(item, true)
			if err != nil || len(args) == 0 {
				continue
			}
			replaced := false
			for i := 1; i < len(args); i++ {
				if strings.Contains(args[i], "%s") {
					args[i] = strings.ReplaceAll(args[i], "%s", link)
					replaced = true
				}
			}
			if !replaced {
				args = append(args, link)
			}
			if exec.CommandContext(ctx, args[0], args[1:]...).Run() == nil || ctx.Err() != nil {
				return nil
			}
		}
	}
	opener := "xdg-open"
	if runtime.GOOS == "darwin" {
		opener = "/usr/bin/open"
	}
	return exec.CommandContext(ctx, opener, link).Run()
}
